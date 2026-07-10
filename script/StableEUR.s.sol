// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from 'forge-std/Script.sol';
import {StableEUR} from '../src/utils/StableEUR.sol';

contract StableEURScript is Script {
    StableEUR public stableEUR;

    function setUp() public {}

    function run() public {
        uint256 deployerPrivateKey = vm.envUint('PRIVATE_KEY');
        address deployer = vm.addr(deployerPrivateKey);

        vm.startBroadcast();

        stableEUR = new StableEUR(deployer);

        vm.stopBroadcast();
    }
}
