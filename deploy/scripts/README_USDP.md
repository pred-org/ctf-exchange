# USDP Token Deployment

This directory contains scripts to deploy the USDP token contract using Foundry.

## Files

- `DeployUSDP.s.sol` - Foundry deployment script for the USDP token
- `deploy_usdp.sh` - Shell script wrapper for easy deployment

## Prerequisites

1. Install [Foundry](https://github.com/foundry-rs/foundry/)
2. Set up environment variables in `.env.local`, `.env.testnet`, or `.env.mainnet`
3. Ensure you have the required environment variables:
   - `PK` - Private key for deployment
   - `RPC_URL` - RPC endpoint for the target network
   - `OWNER` - Address that will own the USDP token

## Environment Variables

Create one of the following environment files:

### .env.local (for local development)
```bash
PK=0x...
RPC_URL=http://localhost:8545
OWNER=0x...
```

### .env.testnet (for testnet deployment)
```bash
PK=0x...
RPC_URL=https://polygon-mumbai.infura.io/v3/YOUR_PROJECT_ID
OWNER=0x...
```

### .env.mainnet (for mainnet deployment)
```bash
PK=0x...
RPC_URL=https://polygon-mainnet.infura.io/v3/YOUR_PROJECT_ID
OWNER=0x...
```

## Deployment

### Using the shell script (recommended)

```bash
# Deploy to local network
./deploy/scripts/deploy_usdp.sh local

# Deploy to testnet
./deploy/scripts/deploy_usdp.sh testnet

# Deploy to mainnet
./deploy/scripts/deploy_usdp.sh mainnet
```

### Using Foundry directly

```bash
# Deploy with specific owner
forge script DeployUSDP \
    --private-key $PK \
    --rpc-url $RPC_URL \
    --broadcast \
    -s "deployUSDP(address)" $OWNER

# Deploy with deployer as owner
forge script DeployUSDP \
    --private-key $PK \
    --rpc-url $RPC_URL \
    --broadcast \
    -s "deployUSDP()"
```

## Contract Details

The USDP token is an ERC20 token with:
- **Name**: USDP
- **Symbol**: USDP
- **Decimals**: 6
- **Owner**: The address specified during deployment
- **Mint Function**: Only the owner can mint new tokens

## Post-Deployment

After deployment, the script will output the deployed contract address. You can verify the deployment by:

1. Checking the contract on the blockchain explorer
2. Verifying the owner address is correct
3. Testing the mint function (if you're the owner)

## Security Notes

- Keep your private key secure and never commit it to version control
- Use different private keys for different networks
- Consider using a hardware wallet for mainnet deployments
- Verify the contract address and owner after deployment
