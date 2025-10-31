#!/usr/bin/env bash

LOCAL=.env.local
TESTNET=.env.testnet
MAINNET=.env

if [ -z $1 ]
then
  echo "usage: deploy_usdp.sh [local || testnet || mainnet]"
  exit 1
elif [ $1 == "local" ]
then
  ENV=$LOCAL
elif [ $1 == "testnet" ]
then
  ENV=$TESTNET
elif [ $1 == "mainnet" ]
then
  ENV=$MAINNET
else
  echo "usage: deploy_usdp.sh [local || testnet || mainnet]"
  exit 1
fi

# Check if environment file exists, if not use .env as fallback
if [ ! -f "$ENV" ]; then
    echo "Environment file $ENV not found, using .env as fallback"
    ENV=.env
fi

source $ENV

# Check if required environment variables are set
if [ -z "$PRIVATE_KEY" ]; then
    echo "ERROR: PRIVATE_KEY environment variable is not set"
    exit 1
fi

if [ -z "$RPC_URL" ]; then
    echo "ERROR: RPC_URL environment variable is not set"
    exit 1
fi

if [ -z "$OWNER" ]; then
    echo "ERROR: OWNER environment variable is not set"
    exit 1
fi

echo "Deploying USDP Token..."

echo "Deploy args:
Owner: $OWNER
RPC URL: $RPC_URL
"

echo "Running deployment..."
OUTPUT="$(forge script scripts/DeployUSDP.s.sol:DeployUSDP \
    --private-key $PRIVATE_KEY \
    --rpc-url $RPC_URL \
    --json \
    --broadcast \
    --with-gas-price 200000000000 \
    -s "deployUSDP(address)" $OWNER)"

echo "Deployment output:"
echo "$OUTPUT"

# Extract the deployed contract address from the deployment output
# Look for the contract address in the output
USDP=$(echo "$OUTPUT" | grep -o '"contract_address":"[^"]*"' | head -1 | cut -d'"' -f4)

if [ -z "$USDP" ]; then
    echo "Failed to extract contract address from deployment output"
    echo "Trying alternative extraction method..."
    # Alternative method: look for the address in the returned value
    USDP=$(echo "$OUTPUT" | grep -o '"returned":"[^"]*"' | head -1 | cut -d'"' -f4)
    # Remove padding if present (32-byte address format)
    if [[ "$USDP" == 0x000000000000000000000000* ]]; then
        USDP="0x${USDP:66}"
    fi
fi

if [ -z "$USDP" ]; then
    echo "ERROR: Could not extract deployed contract address"
    echo "Please check the deployment output manually for the contract address"
    exit 1
fi

echo "USDP deployed at: $USDP"

# Verify the contract
echo "Verifying contract on blockchain explorer..."
if [ "$1" = "testnet" ]; then
    echo "Verifying contract on Base Sepolia (Basescan)..."
    if [ -z "$ETHERSCAN_API_KEY" ]; then
        echo "ERROR: ETHERSCAN_API_KEY environment variable is not set"
        echo "Please set ETHERSCAN_API_KEY in your .env file for contract verification"
        exit 1
    fi
    
    # Verify on Base Sepolia (Basescan)
    echo "Running contract verification..."
    forge verify-contract $USDP src/USDP.sol:USDP \
        --chain-id 84532 \
        --etherscan-api-key $ETHERSCAN_API_KEY \
        --constructor-args $(cast abi-encode "constructor(address)" $OWNER)
    
    if [ $? -eq 0 ]; then
        echo "Contract successfully verified on Basescan!"
        echo "View contract at: https://sepolia.basescan.org/address/$USDP"
    else
        echo "Contract verification failed. You can try manually:"
        echo "forge verify-contract $USDP src/USDP.sol:USDP --chain-id 84532 --etherscan-api-key $ETHERSCAN_API_KEY --constructor-args \$(cast abi-encode \"constructor(address)\" $OWNER)"
    fi
elif [ "$1" = "mainnet" ]; then
    echo "Contract verification command for mainnet:"
    echo "forge verify-contract $USDP src/USDP.sol:USDP --chain-id 137 --etherscan-api-key YOUR_API_KEY --constructor-args $(cast abi-encode "constructor(address)" $OWNER)"
else
    echo "Contract verification not needed for local deployment"
fi

echo "Complete!"
