#!/bin/bash

# SWA POC Setup Helper Script
# This script helps automate some of the POC setup steps for AWS S3 integration

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Function to print colored output
print_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Function to check if command exists
command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# Check prerequisites
check_prerequisites() {
    print_info "Checking prerequisites..."
    
    local missing=0
    
    if ! command_exists aws; then
        print_error "AWS CLI is not installed"
        missing=1
    fi
    
    if ! command_exists jq; then
        print_error "jq is not installed"
        missing=1
    fi
    
    if ! command_exists curl; then
        print_error "curl is not installed"
        missing=1
    fi
    
    if [ $missing -eq 1 ]; then
        print_error "Please install missing prerequisites"
        exit 1
    fi
    
    print_info "All prerequisites met"
}

# Step 1: Create JWKS bucket
create_jwks_bucket() {
    print_info "Creating JWKS bucket..."
    
    read -p "Enter AWS region (default: us-east-1): " AWS_REGION
    AWS_REGION=${AWS_REGION:-us-east-1}
    
    JWKS_BUCKET_NAME="swa-jwks-$(date +%s)"
    
    print_info "Creating bucket: $JWKS_BUCKET_NAME in region: $AWS_REGION"
    
    aws s3 mb s3://$JWKS_BUCKET_NAME --region $AWS_REGION
    
    # Configure for public access
    print_info "Configuring bucket for public access..."
    
    cat > /tmp/public-access-policy.json << EOF
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Sid": "PublicReadGetObject",
            "Effect": "Allow",
            "Principal": "*",
            "Action": "s3:GetObject",
            "Resource": "arn:aws:s3:::$JWKS_BUCKET_NAME/*"
        }
    ]
}
EOF
    
    aws s3api put-bucket-policy --bucket $JWKS_BUCKET_NAME --policy file:///tmp/public-access-policy.json
    aws s3api delete-public-access-block --bucket $JWKS_BUCKET_NAME
    
    print_info "Bucket created: $JWKS_BUCKET_NAME"
    echo "export JWKS_BUCKET_NAME=$JWKS_BUCKET_NAME" >> /tmp/swa-poc-vars.sh
    echo "export AWS_REGION=$AWS_REGION" >> /tmp/swa-poc-vars.sh
    echo "export OIDC_URL=https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com" >> /tmp/swa-poc-vars.sh
    
    print_info "Variables saved to /tmp/swa-poc-vars.sh"
}

# Step 2: Create OIDC provider
create_oidc_provider() {
    print_info "Creating OIDC Identity Provider..."
    
    if [ ! -f /tmp/swa-poc-vars.sh ]; then
        print_error "Please run create_jwks_bucket first"
        exit 1
    fi
    
    source /tmp/swa-poc-vars.sh
    
    AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
    
    print_info "Creating OIDC provider with URL: $OIDC_URL"
    
    # Use standard AWS thumbprint for S3
    THUMBPRINT="9e99a48a9960b14926bb7f3b02e22da2b0ab7280"
    
    aws iam create-open-id-connect-provider \
        --url "$OIDC_URL" \
        --thumbprint-list "$THUMBPRINT" \
        --client-id-list "sts.amazonaws.com" 2>&1 | tee /tmp/oidc-provider-output.json
    
    OIDC_PROVIDER_ARN=$(jq -r '.OpenIDConnectProviderArn' /tmp/oidc-provider-output.json)
    
    echo "export OIDC_PROVIDER_ARN=$OIDC_PROVIDER_ARN" >> /tmp/swa-poc-vars.sh
    echo "export OIDC_PROVIDER_URL=$(echo $OIDC_URL | sed 's|https://||')" >> /tmp/swa-poc-vars.sh
    
    print_info "OIDC Provider created: $OIDC_PROVIDER_ARN"
}

# Step 3: Create IAM role
create_iam_role() {
    print_info "Creating IAM Role..."
    
    if [ ! -f /tmp/swa-poc-vars.sh ]; then
        print_error "Please run previous steps first"
        exit 1
    fi
    
    source /tmp/swa-poc-vars.sh
    
    AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
    
    read -p "Enter SPIFFE ID (e.g., spiffe://example.org/nodegroup/workloads/ubuntu): " SPIFFE_ID
    
    print_info "Creating trust policy for SPIFFE ID: $SPIFFE_ID"
    
    cat > /tmp/trust-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::${AWS_ACCOUNT_ID}:oidc-provider/${OIDC_PROVIDER_URL}"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "${OIDC_PROVIDER_URL}:aud": "sts.amazonaws.com",
          "${OIDC_PROVIDER_URL}:sub": "${SPIFFE_ID}"
        }
      }
    }
  ]
}
EOF
    
    print_info "Creating IAM role: swa-s3-access-role"
    
    aws iam create-role \
        --role-name "swa-s3-access-role" \
        --assume-role-policy-document file:///tmp/trust-policy.json \
        --description "Role for SWA workloads to access S3" 2>&1 | tee /tmp/role-output.json
    
    print_info "Attaching S3 read-only policy..."
    aws iam attach-role-policy \
        --role-name "swa-s3-access-role" \
        --policy-arn "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
    
    ROLE_ARN=$(aws iam get-role --role-name "swa-s3-access-role" --query 'Role.Arn' --output text)
    
    echo "export ROLE_ARN=$ROLE_ARN" >> /tmp/swa-poc-vars.sh
    echo "export SPIFFE_ID=$SPIFFE_ID" >> /tmp/swa-poc-vars.sh
    
    print_info "IAM Role created: $ROLE_ARN"
}

# Step 4: Test token exchange
test_token_exchange() {
    print_info "Testing token exchange..."
    
    if [ ! -f /tmp/swa-poc-vars.sh ]; then
        print_error "Please run previous steps first"
        exit 1
    fi
    
    source /tmp/swa-poc-vars.sh
    
    read -p "Enter JWT token from SWA Agent: " JWT_TOKEN
    
    if [ -z "$JWT_TOKEN" ]; then
        print_error "JWT token is required"
        exit 1
    fi
    
    print_info "Exchanging JWT for AWS credentials..."
    
    CREDENTIALS=$(aws sts assume-role-with-web-identity \
        --role-arn "$ROLE_ARN" \
        --role-session-name "swa-test-session-$(date +%s)" \
        --web-identity-token "$JWT_TOKEN" 2>&1)
    
    if [ $? -eq 0 ]; then
        print_info "Token exchange successful!"
        echo "$CREDENTIALS" | jq
        
        ACCESS_KEY=$(echo "$CREDENTIALS" | jq -r '.Credentials.AccessKeyId')
        SECRET_KEY=$(echo "$CREDENTIALS" | jq -r '.Credentials.SecretAccessKey')
        SESSION_TOKEN=$(echo "$CREDENTIALS" | jq -r '.Credentials.SessionToken')
        
        print_info "Testing credentials..."
        export AWS_ACCESS_KEY_ID=$ACCESS_KEY
        export AWS_SECRET_ACCESS_KEY=$SECRET_KEY
        export AWS_SESSION_TOKEN=$SESSION_TOKEN
        
        aws sts get-caller-identity
        
        print_info "Credentials are valid!"
    else
        print_error "Token exchange failed:"
        echo "$CREDENTIALS"
    fi
}

# Main menu
main() {
    print_info "SWA POC Setup Helper"
    echo ""
    echo "1. Check prerequisites"
    echo "2. Create JWKS bucket"
    echo "3. Create OIDC provider"
    echo "4. Create IAM role"
    echo "5. Test token exchange"
    echo "6. Show current configuration"
    echo "7. Exit"
    echo ""
    
    read -p "Select an option (1-7): " choice
    
    case $choice in
        1)
            check_prerequisites
            ;;
        2)
            create_jwks_bucket
            ;;
        3)
            create_oidc_provider
            ;;
        4)
            create_iam_role
            ;;
        5)
            test_token_exchange
            ;;
        6)
            if [ -f /tmp/swa-poc-vars.sh ]; then
                print_info "Current configuration:"
                cat /tmp/swa-poc-vars.sh
            else
                print_warn "No configuration found. Run setup steps first."
            fi
            ;;
        7)
            print_info "Exiting..."
            exit 0
            ;;
        *)
            print_error "Invalid option"
            ;;
    esac
    
    echo ""
    read -p "Press Enter to continue..."
    main
}

# Run main menu
main



