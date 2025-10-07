// SPDX-License-Identifier: SEE LICENSE IN LICENSE
pragma solidity 0.8.19;

import {Test} from "lib/forge-std/src/Test.sol";

import {Raffle} from "src/Raffle.sol";
import {DeployRaffle} from "script/DeployRaffle.s.sol";
import {HelperConfig} from "script/HelperConfig.s.sol";
import {Vm} from "lib/forge-std/src/Vm.sol";
import {VRFCoordinatorV2_5Mock} from "lib/chainlink-brownie-contracts/contracts/src/v0.8/vrf/mocks/VRFCoordinatorV2_5Mock.sol";
import {CodeConstants} from "script/HelperConfig.s.sol";
import {LinkToken} from "test/mocks/LinkTokens.sol";
import {CreateSubscription, FundSubscription, AddConsumer} from "script/Interactions.s.sol";

/**
 * @title Interaction Script Tests
 * @author kylo_sky
 * @notice Tests CreateSubscription, FundSubscription, and AddConsumer scripts
 * @dev Uses VRFCoordinatorV2_5Mock and LinkToken mock for local testing
 * This contract is not production-ready and is intended for educational use only.
 */

contract InteractionsTest is Test, CodeConstants {
    /* /////////////////////////////////////////////////////////////
                                Contracts
    ////////////////////////////////////////////////////////////// */
    CreateSubscription internal createSub;
    FundSubscription internal fundSub;
    AddConsumer internal addCons;

    VRFCoordinatorV2_5Mock internal vrfMock;
    LinkToken internal link;

    Raffle internal raffle;
    HelperConfig internal helperConfig;

    /* /////////////////////////////////////////////////////////////
                                Config & State
    ////////////////////////////////////////////////////////////// */
    address internal ACCOUNT;
    uint256 internal subId;

    uint256 entranceFee;
    uint256 interval;
    address vrfCoordinator;
    bytes32 gasLane;
    uint256 subscriptionId;
    uint32 callbackGasLimit;

    address internal PLAYER = makeAddr("player1");
    uint256 internal constant STARTING_PLAYER_BALANCE = 10 ether;

    /* /////////////////////////////////////////////////////////////
                                Setup
    ////////////////////////////////////////////////////////////// */
    function setUp() external {
        // Use a single mock coordinator for all integration flows so the
        // raffle and the scripts operate against the same coordinator.
        entranceFee = 0.01 ether;
        interval = 30;
        gasLane = bytes32(
            0x787d74caea10b2b357790d5b5247c2f63d1d91572a9846f780606e4d953677ae
        );
        callbackGasLimit = 500000;

        // Deploy mocks
        // set weiPerUnitLink to 1e18 so token payment calculation (1e18 * rawPayment / weiPerUnitLink)
        // results in a reasonable payment amount instead of scaling up by 1e18.
        vrfMock = new VRFCoordinatorV2_5Mock(0.25 ether, 1e9, int256(1e18));
        link = new LinkToken();

        // Use the test contract as the account that will own the subscription
        ACCOUNT = address(this);

        // Create a subscription on the mock and fund it
        vm.startBroadcast(ACCOUNT);
        subId = vrfMock.createSubscription();
        vrfMock.fundSubscription(subId, 1000 ether);
        vm.stopBroadcast();

        // Deploy the raffle pointing at the mock coordinator and the created subscription
        vm.startBroadcast(ACCOUNT);
        raffle = new Raffle(
            entranceFee,
            interval,
            address(vrfMock),
            gasLane,
            subId,
            callbackGasLimit
        );
        vm.stopBroadcast();

        // Deploy interaction scripts
        createSub = new CreateSubscription();
        fundSub = new FundSubscription();
        addCons = new AddConsumer();

        // ACCOUNT already set above to the test contract address

        // Give the test players ETH
        vm.deal(PLAYER, STARTING_PLAYER_BALANCE);
    }

    /*//////////////////////////////////////////////////////////////
                        Create Subscription
    //////////////////////////////////////////////////////////////*/

    function testCreateSubscriptionWorks() public {
        (uint256 newSubId, address returnedCoordinator) = createSub
            .createSubscription(address(vrfMock), ACCOUNT);
        assertGt(newSubId, 0);
        assertEq(returnedCoordinator, address(vrfMock));
        subId = newSubId;
    }

    function testCreateSubscriptionRevertsIfCoordinatorIsZero() public {
        vm.expectRevert();
        createSub.createSubscription(address(0), ACCOUNT);
    }

    /*//////////////////////////////////////////////////////////////
                        Fund Subscription
    //////////////////////////////////////////////////////////////*/

    modifier createdSub() {
        (subId, ) = createSub.createSubscription(address(vrfMock), ACCOUNT);
        _;
    }

    function testFundSubscriptionAddsBalance() public createdSub {
        vm.chainId(LOCAL_CHAIN_ID);
        (uint96 beforeBalance, , , , ) = vrfMock.getSubscription(subId);

        fundSub.fundSubscription(
            address(vrfMock),
            subId,
            address(link),
            ACCOUNT
        );

        (uint96 afterBalance, , , , ) = vrfMock.getSubscription(subId);
        assertGt(afterBalance, beforeBalance);
    }

    function testFundSubscriptionRevertsOnInvalidSubId() public {
        vm.chainId(LOCAL_CHAIN_ID);
        vm.expectRevert();
        fundSub.fundSubscription(address(vrfMock), 0, address(link), ACCOUNT);
    }

    /*//////////////////////////////////////////////////////////////
                        Add Consumer
    //////////////////////////////////////////////////////////////*/

    modifier fundedSub() {
        // If a subscription was already created in setUp(), reuse it.
        // Otherwise create a new subscription and fund it.
        if (subId == 0) {
            (subId, ) = createSub.createSubscription(address(vrfMock), ACCOUNT);
        }
        vm.chainId(LOCAL_CHAIN_ID);
        fundSub.fundSubscription(
            address(vrfMock),
            subId,
            address(link),
            ACCOUNT
        );
        _;
    }

    /*//////////////////////////////////////////////////////////////
                        Add Consumer tests
    //////////////////////////////////////////////////////////////*/

    function testAddConsumerAddsConsumer() public fundedSub {
        // initially not added
        bool wasAddedBefore = vrfMock.consumerIsAdded(subId, address(raffle));
        assertEq(wasAddedBefore, false);

        // add the raffle as a consumer via the script helper
        addCons.addConsumer(address(raffle), address(vrfMock), subId, ACCOUNT);

        // now it should be added
        bool wasAddedAfter = vrfMock.consumerIsAdded(subId, address(raffle));
        assertEq(wasAddedAfter, true);
    }

    function testAddConsumerRevertsIfNotSubOwner() public fundedSub {
        // Try to add consumer using a different account (not the subscription owner)
        address badAccount = address(0xBEEF);
        vm.expectRevert();
        addCons.addConsumer(
            address(raffle),
            address(vrfMock),
            subId,
            badAccount
        );
    }

    /*//////////////////////////////////////////////////////////////
                        End-to-end integration
    //////////////////////////////////////////////////////////////*/

    function testEndToEndRaffleFlowWorks() public fundedSub {
        // Ensure raffle is a consumer before making requests
        addCons.addConsumer(address(raffle), address(vrfMock), subId, ACCOUNT);

        // Have several players enter the raffle
        vm.prank(PLAYER);
        raffle.enterRaffle{value: entranceFee}();

        // Add some extra entrants
        for (uint256 i = 2; i <= 4; i++) {
            address p = address(uint160(i));
            vm.deal(p, 1 ether);
            vm.prank(p);
            raffle.enterRaffle{value: entranceFee}();
        }

        // Ensure the raffle contract has ETH to pay out the winner
        vm.deal(address(raffle), 1 ether);

        // Move time forward so upkeep can run
        vm.warp(block.timestamp + interval + 1);
        vm.roll(block.number + 1);

        // Call performUpkeep which will request randomness
        vm.recordLogs();
        raffle.performUpkeep("");
        Vm.Log[] memory entries = vm.getRecordedLogs();
        bytes32 requestId = entries[1].topics[1];

        // Fulfill the request using the mock coordinator
        vrfMock.fulfillRandomWords(uint256(requestId), address(raffle));

        // Assertions: recent winner should be set and raffle reset
        address recentWinner = raffle.getRecentWinner();
        assertTrue(recentWinner != address(0));
        assertEq(
            uint256(raffle.getRaffleState()),
            uint256(Raffle.RaffleState.OPEN)
        );
    }
}
