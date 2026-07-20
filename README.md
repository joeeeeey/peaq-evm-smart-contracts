# PEAQ EVM Smart Contracts

This repository contains the smart contracts for PEAQ's EVM Gas Station implementation, built using Foundry or Hardhat.

The V3 contracts bind refund recipients, deadlines, and nested machine-owner signatures in EIP-712 authorizations. Direct factory calls use a target-and-selector allowlist, machine execution accepts only factory-deployed accounts, and admin-controlled limits cap refunds and storage funding per transaction and batch.

## Overview

The Gas Station Factory enables gasless transactions for machines on the PEAQ network, allowing them to execute transactions without holding native tokens. Key features include:

- Machine Smart Account deployment
- Gasless transaction execution
- Balance management for gas station operations
- EIP-712 compliant signatures
- Role-based access control


## Install

Clone with submodules and install the locked Node dependencies:

```shell
git submodule update --init --recursive
npm ci
```

## Build and test

Hardhat and Foundry use the same Solidity, optimizer, `viaIR`, and London EVM settings.

```shell
npm run compile
forge build --sizes
forge fmt --check
forge test -vvv
```

The end-to-end suite covers allowlist enforcement, refund and storage-funding caps, refund-recipient binding, signature expiry, nested-signature integrity, machine-account provenance, atomic machine batches, and isolated partial cross-machine batches.

## Usage Forge

### Install Forge

Use the Foundry version pinned in `.github/workflows/test.yml`.

### Create and set .env file:
Look at the `.env.example` for a structure. Prefix keys and addresses with `0x`

### Compile contracts

```shell
forge build
```
### Deploy
You have the option to either deploy on PEAQ or AGUNG networks. For testing purposes default to AGUNG.

There is a slight differentiation between the gas fees between the networks. Please use the `.env.example` defined values for generic configuration.


#### Deploy on PEAQ

```
forge script script/foundry/DeployMachineStationFactory.s.sol:DeployGasStation --rpc-url <rpc_url> --broadcast
```

#### Deploy AGUNG
```
forge script script/foundry/DeployMachineStationFactoryAGUNG.s.sol:DeployGasStation --rpc-url <rpc_url> --broadcast --gas-estimate-multiplier 300 --slow
```

The Agung deployment scripts set the admin storage-funding ceilings before applying the network-specific funding amount.

## Usage Hardhat

### Deploy
#### Deploy on PEAQ
```
npx hardhat run script/hardhat/DeployMachineStationFactory.js --network peaq
```
#### Deploy on AGUNG
```
npx hardhat run script/hardhat/DeployMachineStationFactoryAGUNG.js --network agung
```
