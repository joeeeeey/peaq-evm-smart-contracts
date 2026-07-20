require("@nomicfoundation/hardhat-ethers");
require("dotenv").config();

const networks = {};

if (process.env.BASE_URL_AGUNG && process.env.DEPLOYER_PRIVATE_KEY) {
  networks.agung = {
    url: process.env.BASE_URL_AGUNG,
    accounts: [process.env.DEPLOYER_PRIVATE_KEY],
    chainId: 9990,
  };
}

if (process.env.BASE_URL_PEAQ && process.env.DEPLOYER_PRIVATE_KEY) {
  networks.peaq = {
    url: process.env.BASE_URL_PEAQ,
    accounts: [process.env.DEPLOYER_PRIVATE_KEY],
    chainId: 3338,
  };
}

/** @type import('hardhat/config').HardhatUserConfig */
module.exports = {
  solidity: {
    version: "0.8.25",
    settings: {
      viaIR: true,
      evmVersion: "london",
      optimizer: {
        enabled: true,
        runs: 200,
      },
    },
  },
  networks,
  paths: {
    sources: "./src",
    tests: "./test",
    cache: "./cache",
    artifacts: "./artifacts",
  },
};
