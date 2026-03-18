#!/bin/bash

# =====================================================
# Build and Push NiFi CDC Image to Snowflake
# =====================================================

set -e  # Exit on any error

# Load environment variables
if [ -f .env ]; then
    export $(cat .env | grep -v '^#' | xargs)
else
    echo "Error: .env file not found. Copy .env.example to .env and configure it."
    exit 1
fi

echo "=================================================="
echo "Building and Pushing NiFi CDC to Snowflake"
echo "=================================================="

# Step 1: Build Docker image
echo ""
echo "Step 1: Building Docker image..."
docker build -t ${DOCKER_IMAGE_NAME}:${DOCKER_IMAGE_TAG} .

if [ $? -eq 0 ]; then
    echo "✓ Docker image built successfully"
else
    echo "✗ Failed to build Docker image"
    exit 1
fi

# Step 2: Get Snowflake repository URL
echo ""
echo "Step 2: Getting Snowflake repository URL..."
echo "Please run this SQL in Snowflake and copy the repository_url:"
echo ""
echo "USE DATABASE NIFI_DATABASE;"
echo "USE SCHEMA NIFI_SCHEMA;"
echo "SHOW IMAGE REPOSITORIES;"
echo ""
read -p "Enter the Snowflake repository URL (e.g., your-account.registry.snowflakecomputing.com/nifi_database/nifi_schema/nifi_image_repo): " REPO_URL

if [ -z "$REPO_URL" ]; then
    echo "Error: Repository URL cannot be empty"
    exit 1
fi

# Step 3: Login to Snowflake registry
echo ""
echo "Step 3: Logging into Snowflake registry..."
echo "Please enter your Snowflake credentials:"
docker login ${REPO_URL} -u ${SNOWFLAKE_USER}

if [ $? -eq 0 ]; then
    echo "✓ Successfully logged into Snowflake registry"
else
    echo "✗ Failed to login to Snowflake registry"
    exit 1
fi

# Step 4: Tag image for Snowflake
echo ""
echo "Step 4: Tagging image for Snowflake..."
FULL_IMAGE_PATH="${REPO_URL}/${DOCKER_IMAGE_NAME}:${DOCKER_IMAGE_TAG}"
docker tag ${DOCKER_IMAGE_NAME}:${DOCKER_IMAGE_TAG} ${FULL_IMAGE_PATH}

if [ $? -eq 0 ]; then
    echo "✓ Image tagged successfully"
else
    echo "✗ Failed to tag image"
    exit 1
fi

# Step 5: Push image to Snowflake
echo ""
echo "Step 5: Pushing image to Snowflake..."
docker push ${FULL_IMAGE_PATH}

if [ $? -eq 0 ]; then
    echo "✓ Image pushed successfully"
else
    echo "✗ Failed to push image"
    exit 1
fi

# Step 6: Display next steps
echo ""
echo "=================================================="
echo "✓ Build and Push Complete!"
echo "=================================================="
echo ""
echo "Next Steps:"
echo "1. Verify the image in Snowflake:"
echo "   USE DATABASE NIFI_DATABASE;"
echo "   USE SCHEMA NIFI_SCHEMA;"
echo "   SHOW IMAGES IN IMAGE REPOSITORY NIFI_IMAGE_REPO;"
echo ""
echo "2. Create the service using deploy-service.sh"
echo ""
echo "Image location: ${FULL_IMAGE_PATH}"



