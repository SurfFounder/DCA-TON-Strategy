// Rewritten in Tact from v5.3 (patched)
// ============================================================

//
// SECTION 1 — MESSAGES & OP-CODES
//

// Incoming op-codes
const OP_WITHDRAW_USDT: Int = 2;
const OP_CLAIM_TON: Int = 3;
const OP_SET_DCA_WALLET: Int = 4; // setter for pool jUSDT wallet address
const OP_JETTON_TRANSFER_NOTIFICATION: Int = 0x7362d09c;
const OP_STONFI_PAY_TO: Int = 0x657b54f5; // Router callback pay_to v2
const OP_EXCESSES: Int = 0xd53276db;             // Jetton wallet gas excess
const OP_PTON_TON_TRANSFER: Int = 0x01f3835d;    // pTON wallet transfers TON
const OP_CLAIM_ALL: Int = 0x434C414D;            // 'CLAM' — claim all accruals (accumulative)
const OP_WITHDRAW_FEES: Int = 0x57464545;        // 'WFEE' — withdraw platform fees
const OP_SKIM_EXCESS: Int = 0x534B494D;        // 'SKIM'
const OP_ADMIN_FAIL_CYCLE: Int = 0x414C524D;     // 'ALRM' — force remove pending by cycleId

// Outgoing op-codes
const OP_JETTON_TRANSFER: Int = 0xf8a7ea5;
const OP_STONFI_SWAP: Int = 0x6664de2a;   // swap-payload v2

// Error codes
const ERROR_UNAUTHORIZED: Int = 101;
const ERROR_NOT_ENOUGH_FUNDS_FOR_SWAP: Int = 102;
const ERROR_INVALID_OP: Int = 104;
const ERROR_CYCLE_NOT_FOUND: Int = 105;
const ERROR_ALREADY_CLAIMED: Int = 106;
const ERROR_INSUFFICIENT_USER_BALANCE: Int = 107;
const ERROR_INVALID_CYCLE_DATA: Int = 109;
const ERROR_SIGNATURE_VERIFICATION_FAIL: Int = 110;

//
// SECTION 2 — CONSTANTS
//

const MIN_TON_FOR_STORAGE: Int = 55000000;   // 0.055 TON
const MIN_SWAP_THRESHOLD: Int = 10000;    // 0.01 jUSDT (6 decimals)

const JETTON_TRANSFER_GAS: Int = 300000000; // 0.30 TON
const USDT_WITHDRAW_GAS: Int = 150000000;   // 0.15 TON
const FWD_GAS_IN_BODY: Int = 240000000;     // 0.24 TON, forward gas for STON.fi Router
const MIN_PLATFORM_FEE_WITHDRAW: Int = 400; // 0.0000004 TON
const SCALE: Int = 1_000_000_000;            // fixed-point scale for indices
const MIN_RUNTIME_RESERVE: Int = 600_000_000;  // 0.6 TON, operational buffer

// pTON wallet used by STON.fi Router - now set during deploy

// --- STON.fi API v2.1 payload types (MUST be at top level) ---
message(0x6664de2a) StonfiSwap {
    otherTokenWallet: Address;
    refundAddress: Address;
    excessesAddress: Address;
    deadline: Int as uint64;
    additionalData: SwapAdditionalData;
}

struct SwapAdditionalData {
    minOut: Int as coins = 1;
    receiverAddress: Address;
    fwdGas: Int as coins = 0;
    customPayload: Cell? = null;
    refundFwdGas: Int as coins = 0;
    refundPayload: Cell? = null;
    refFee: Int as uint16 = 10;
    referralAddress: Address? = null;
}

//
// SECTION 3 — MESSAGES & DATA STRUCTURES
//

// Message for receiving jUSDT deposits from users' jetton wallets
message(0x7362d09c) JettonTransferNotification {
    queryId: Int as uint64;
    amount: Int as coins;
    sender: Address;                    // jetton wallet owner
    forwardPayload: Slice as remaining; // TEP-74: forward_payload:(Either Cell ^Cell)
}

// Message to initiate a withdrawal of jUSDT
message(0x45575913) WithdrawUSDT {
    queryId: Int as uint64;
    amount: Int as coins;
    userJettonWallet: Address?; // Optional: if not provided, sender() is used
}

// Message to claim resulting TON after a swap cycle
message ClaimTON {
    queryId: Int as uint64;
    cycleId: Int as uint32;
}

// Message for receiving gas leftovers from jetton wallet
message(OP_EXCESSES) Excesses {
    queryId: Int as uint64;
}

// Message from pTON wallet that delivers the swapped TON
message(OP_PTON_TON_TRANSFER) PtonTonTransfer {
    queryId: Int as uint64;
    tonAmount: Int as coins;
    refundAddress: Address;
    forwardPayload: Slice as remaining;
}

message(OP_SET_DCA_WALLET) SetDcaWallet {
    queryId: Int as uint64;
    newWallet: Address;      // jUSDT wallet of this pool (derived from jUSDT master + pool address)
}

// Callback from STON.fi router after a swap
message(0x657b54f5) StonfiPayTo {
    queryId: Int as uint64;
    toAddress: Address;
    excessesAddress: Address;
    originalCaller: Address;
    routerExitCode: Int as uint32;
    customPayload: Cell?;   // (Maybe ^Cell) - correct
    additionalInfo: Cell;   // ^[...] - required by TL-B
}

message(OP_CLAIM_ALL) ClaimAll { queryId: Int as uint64; }
message(OP_WITHDRAW_FEES) WithdrawFees { queryId: Int as uint64; }

message(OP_SKIM_EXCESS) SkimExcess {
    queryId: Int as uint64;
}

// Admin "emergency" method: mark cycle as failed and remove reservation
message(OP_ADMIN_FAIL_CYCLE) AdminFailCycle {
    queryId: Int as uint64;
    cycleId: Int as uint32;
}

message(0x45584543) ExecuteSwap { // 'EXEC'
    minTonOut: Int as coins;
    bps: Int as uint16; // pool share for swap, 1..10000 (0.01%..100%)
}

// Stores the result of a completed swap cycle
struct CycleResult {
    usdtSwapped: Int;   // actual jUSDT sent to swap (for UI)
    tonReceived: Int;   // received TON (net after DEX fees)
}

// Stores the state of a swap-in-progress for a particular cycle
struct SwapPool {
    totalUsdt: Int;              // Total jUSDT sent to swap
    userBalances: map<Address, Int>; // Snapshot of user contributions for this cycle
}

// Cycle metadata (for indexes/rollback/pending accounting)
struct CycleMeta {
    unitsAtSwap: Int;   // totalActiveUsdt snapshot BEFORE sale
    amountToSwap: Int;  // unitsAtSwap * bps / 10000 (fixed for accuracy)
    bps: Int;           // pool share in bps
    failed: Int;        // 0/1
}

// Getters return types (Tact doesn't support tuple return types)
struct PoolData {
    totalActiveUsdt: Int;
    nextCycleId: Int;
}

// Extended pool summary
struct PoolStats {
    totalActiveUsdt: Int;
    pendingBpsTotal: Int;
    consumptionIndex: Int;
    accTonPerActiveUnit: Int;
    tonReceivedTotal: Int;
    tonPaidToUsersTotal: Int;
    platformFeesAccruedTon: Int;
    platformFeesWithdrawnTotal: Int;
    tonUserUnclaimedEstimate: Int;
    contractTonBalance: Int;
    nextCycleId: Int;
}

// User view
struct UserView {
    usdtActiveNow: Int;            // current active before settle
    usdtActiveAfterSettle: Int;    // active after applying commits
    withdrawableNow: Int;          // amount withdrawable now (considering pending)
    tonPendingGross: Int;          // claimable without fee (TON)
    tonPendingAfterFee: Int;       // claimable after 0.7% fee (TON)
    lastConsPaid: Int;             // diagnostic indices
    lastAccPaid: Int;
}

// Status of a specific cycle
struct CycleStatus {
    exists: Int;        // 0/1 — does meta exist?
    pending: Int;       // 0/1 — awaiting TON (not success/failed)
    failed: Int;        // 0/1
    unitsAtSwap: Int;   // snapshot of totalActiveUsdt
    amountToSwap: Int;  // how much USDT was sent
    bps: Int;           // share of the pool
    usdtSwapped: Int;   // for UI: echo from cycleResults
    tonReceived: Int;   // 0 if pending/failed
}

struct ConfigData {
    ownerAddress: Address;
    ownerPublicKey: Int;
    routerAddress: Address;
    proxyTonWalletAddress: Address;
    jusdtMasterAddress: Address;
    dcaWalletAddress: Address;
    feeAddress: Address;
    platformFeeBps: Int; // e.g., 70 = 0.7%
}

// Helper message for creating a TEP-74 jetton transfer body
message TokenTransfer {
    queryId: Int as uint64;
    amount: Int as coins;
    destination: Address;
    responseDestination: Address;
    customPayload: Cell?;
    forwardTonAmount: Int as coins;
    forwardPayload: Cell?;
}

//
// SECTION 4 — CONTRACT
//

contract DcaPool {
    //
    // --- Storage ---
    //

    // Configuration
    ownerAddress: Address;
    ownerPublicKey: Int;
    routerAddress: Address;
    proxyTonWalletAddress: Address; // pTON wallet for Router
    jusdtMasterAddress: Address;
    dcaWalletAddress: Address; // This contract's own jUSDT wallet address
    feeAddress: Address;
    platformFeeBps: Int; // default 0.7% = 70 bps

    // === Accumulative model based on "active" units (MasterChef-like) ===
    accTonPerActiveUnit: Int;        // TON*SCALE / 1 USDT_active (cumulative)
    consumptionIndex: Int;           // total sold in bps*SCALE (committed only on success)
    pendingBpsTotal: Int;            // total pending reserve (in bps), for withdrawal limits

    // per user
    userConsPaid: map<Address, Int>;     // consumptionIndex at the time of the last settlement
    userAccActivePaid: map<Address, Int>; // accTonPerActiveUnit at the time of the last fixation
    userPendingTonScaled: map<Address, Int>; // accumulated rewards in TON*SCALE (before payment)

    // platform fee
    platformFeesAccruedTon: Int;     // accumulated platform fee (in nanotons)
    // TON aggregates for analytics
    tonReceivedTotal: Int;           // total TON received from pTON
    tonPaidToUsersTotal: Int;        // total TON paid to users
    platformFeesWithdrawnTotal: Int; // total withdrawn by owner (platform fees)

    // Pool State (mutable)
    nextCycleId: Int;
    activeBalances: map<Address, Int>; // jUSDT deposited by users, awaiting swap
    totalActiveUsdt: Int;
    swappingPools: map<Int, SwapPool>;   // (legacy, for compatibility with ClaimTON)
    cycleResults: map<Int, CycleResult>; // Completed cycle results (for UI/audit)
    cycleMeta: map<Int, CycleMeta>;      // cycle metadata (pending/commit/rollback)

    // Rate Limiting for execute_swap
    retryCount: Int;
    lastAttempt: Int;

    //
    // --- Initialization ---
    //
    init(
        ownerAddress: Address,
        ownerPublicKey: Int,
        routerAddress: Address,
        proxyTonWalletAddress: Address,
        jusdtMasterAddress: Address,
        dcaWalletAddress: Address,
        feeAddress: Address,
        platformFeeBps: Int
    ) {
        self.ownerAddress = ownerAddress;
        self.ownerPublicKey = ownerPublicKey;
        self.routerAddress = routerAddress;
        self.proxyTonWalletAddress = proxyTonWalletAddress;
        self.jusdtMasterAddress = jusdtMasterAddress;
        self.dcaWalletAddress = dcaWalletAddress; // Placeholder address will be here on deploy
        self.feeAddress = feeAddress;
        self.platformFeeBps = platformFeeBps;

        self.nextCycleId = 0;
        self.activeBalances = emptyMap();
        self.totalActiveUsdt = 0;
        self.swappingPools = emptyMap();
        self.cycleResults = emptyMap();
        self.cycleMeta = emptyMap();
        self.retryCount = 0;
        self.lastAttempt = 0;

        self.accTonPerActiveUnit = 0;
        self.consumptionIndex = 0;
        self.pendingBpsTotal = 0;
        self.userConsPaid = emptyMap();
        self.userAccActivePaid = emptyMap();
        self.userPendingTonScaled = emptyMap();
        self.platformFeesAccruedTon = 0;
        self.tonReceivedTotal = 0;
        self.tonPaidToUsersTotal = 0;
        self.platformFeesWithdrawnTotal = 0;
    }

    //
    // --- Receive Functions (Internal Messages) ---
    //

    // Owner-only setter to bind pool to its jUSDT wallet (per TEP-74 flow)
    receive(msg: SetDcaWallet) {
        require(sender() == self.ownerAddress, "UNAUTHORIZED");
        self.dcaWalletAddress = msg.newWallet;
    }

    // Main entry point for internal messages
    receive(msg: JettonTransferNotification) {
        // TEP-74: TransferNotification is sent by the *recipient's* jetton wallet.
        // Accept only if the sender is our pool's jUSDT wallet.
        require(sender() == self.dcaWalletAddress, "Jetton Notify from foreign wallet");

        // --- Standard deposit processing ---
        require(msg.amount >= MIN_SWAP_THRESHOLD, "Deposit amount is too small");
        // Prevent deposits between EXEC and TON arrival from being included in current swap
        require(self.pendingBpsTotal == 0, "deposit locked while swap pending");

        // 1) First accrue rewards based on current index
        self._accrueReward(msg.sender);
        // 2) Account for committed sales (reduce active balance by sold share)
        self._settleUser(msg.sender);

        let cbOpt2: Int? = self.activeBalances.get(msg.sender); // msg.sender = owner from notification
        let currentBalance: Int = 0;
        if (cbOpt2 != null) {
            currentBalance = cbOpt2!!;
        }
        let newBal: Int = currentBalance + msg.amount;
        self.activeBalances.set(msg.sender, newBal);
        self.totalActiveUsdt += msg.amount;
        // sync points
        self.userConsPaid.set(msg.sender, self.consumptionIndex);
        self.userAccActivePaid.set(msg.sender, self.accTonPerActiveUnit);
    }

    receive(msg: WithdrawUSDT) {
        let ownerTonAddr: Address = sender(); // dictionary key = owner's TON address (as in deposit)
        // 1) First, accrue all unpaid rewards on the current active balance
        self._accrueReward(ownerTonAddr);
        // 2) Then, write off the "sold" share of assets based on commits
        self._settleUser(ownerTonAddr);

        let requiredGasWd: Int = USDT_WITHDRAW_GAS;
        require(context().value >= requiredGasWd, "Not enough TON for withdraw gas");

        let ubOpt: Int? = self.activeBalances.get(ownerTonAddr);
        let userBalance: Int = 0;
        if (ubOpt != null) {
            userBalance = ubOpt!!;
        }
        require(userBalance >= msg.amount, "Insufficient user balance");

        // Withdrawal limit considering pending cycles: leave the reserved share
        let allowedBps: Int = 10000 - self.pendingBpsTotal;
        if (allowedBps < 0) { allowedBps = 0; }
        let maxWithdraw: Int = (userBalance * allowedBps) / 10000;
        require(msg.amount <= maxWithdraw, "Exceeds withdrawable during pending");

        self.activeBalances.set(ownerTonAddr, userBalance - msg.amount);
        self.totalActiveUsdt -= msg.amount;
        // update index base after balance change
        self.userAccActivePaid.set(ownerTonAddr, self.accTonPerActiveUnit);

        // Send jUSDT back to the user from our jetton wallet
        send(SendParameters{
            to: self.dcaWalletAddress,
            value: USDT_WITHDRAW_GAS,
            mode: SendPayFwdFeesSeparately + SendIgnoreErrors,
            body: tokenTransfer(
               (msg.userJettonWallet == null ? ownerTonAddr : msg.userJettonWallet!!),
                myAddress(),
                msg.amount,
                0,
                null,
                0
            )
        });

        if (context().value > requiredGasWd) {
            let refundWd: Int = context().value - requiredGasWd;
            if (refundWd > 0) {
                send(SendParameters{
                    to: ownerTonAddr,
                    value: refundWd,
                    mode: SendIgnoreErrors
                });
            }
        }
    }

    // === Legacy per-cycle claim (kept for compatibility; new cycles don't use it) ===
    receive(msg: ClaimTON) {
        let cycleId: Int = msg.cycleId;
        let userAddr: Address = sender();

        let result: CycleResult = self.cycleResults.get(cycleId)!!;
        let pool: SwapPool = self.swappingPools.get(cycleId)!!;

        require(result.usdtSwapped > 0, "Invalid cycle data: no USDT was swapped");

        let userUsdt: Int = pool.userBalances.get(userAddr)!!;
        require(userUsdt > 0, "User has already claimed or did not participate");

        // Calculate user's share of TON
        let userTon: Int = userUsdt * result.tonReceived / result.usdtSwapped;

        // We hold our commission in the pool (STON.fi is already net)
        let feeTon: Int = userTon * self.platformFeeBps / 10000;
        if (feeTon > 0) { self.platformFeesAccruedTon += feeTon; }

        // Send TON to user
        let sendTon: Int = userTon - feeTon;
        if (sendTon > 0) {
            send(SendParameters{
                to: userAddr,
                value: sendTon,
                mode: SendIgnoreErrors
            });
        }

        // Mark user's balance as claimed by removing them from the map
        pool.userBalances.set(userAddr, null);
        self.swappingPools.set(cycleId, SwapPool{
            totalUsdt: pool.totalUsdt,
            userBalances: pool.userBalances
        });

        let refundClLegacy: Int = context().value;
        if (refundClLegacy > 0) {
            send(SendParameters{
                to: userAddr,
                value: refundClLegacy,
                mode: SendIgnoreErrors
            });
        }
    }
    // === New claim: withdraw ALL accrued TON from "active" units accumulator ===
    receive(msg: ClaimAll) {
        let u: Address = sender();
        // 1) Accrue reward based on the current index for their CURRENT active balance
        self._accrueReward(u);
        // 2) Reduce the active balance by the committed sales (so the balance becomes "post-sale")
        self._settleUser(u);
        // 3) Take everything accrued from the buffer
        let pendingScaled: Int = (self.userPendingTonScaled.get(u) == null) ? 0 : self.userPendingTonScaled.get(u)!!;
        if (pendingScaled <= 0) { return; }
        let pending: Int = pendingScaled / SCALE;
        if (pending <= 0) { return; }
        // Hold our commission (0.7% by default)
        let feeTon: Int = (pending * self.platformFeeBps) / 10000;
        if (feeTon > 0) { self.platformFeesAccruedTon += feeTon; }
        let toSend: Int = pending - feeTon;
        if (toSend > 0) {
            send(SendParameters{
                to: u,
                value: toSend,
                mode: SendIgnoreErrors
            });
            self.tonPaidToUsersTotal += toSend;
        }
        // zero out the buffer
        self.userPendingTonScaled.set(u, 0);
        // and update the index bases
        self.userAccActivePaid.set(u, self.accTonPerActiveUnit);
        self.userConsPaid.set(u, self.consumptionIndex);

        let refundCl: Int = context().value;
        if (refundCl > 0) {
            send(SendParameters{
                to: u,
                value: refundCl,
                mode: SendIgnoreErrors
            });
        }
    }

    receive(msg: StonfiPayTo) { // Router callback
        require(sender() == self.routerAddress, "Router only");
        // On success just wait for PtonTonTransfer; reset retries
        if (msg.routerExitCode == 0) { self.retryCount = 0; return; }
        // === FAIL-PATH: rollback pending reservations by cycleId ===
        if (msg.customPayload != null) {
            let s: Slice = msg.customPayload!!.beginParse();
            let cycleId: Int = s.loadUint(32);
            let meta: CycleMeta = self.cycleMeta.get(cycleId)!!;
            if (meta.failed == 0) {
                // remove pending reservation
                self.pendingBpsTotal -= meta.bps;
                if (self.pendingBpsTotal < 0) { self.pendingBpsTotal = 0; }
                meta.failed = 1;
                self.cycleMeta.set(cycleId, meta);
                // UI: 0 TON
                self.cycleResults.set(cycleId, CycleResult{ usdtSwapped: 0, tonReceived: 0 });
            }
        }
    }
        // Emergency pending reset for specific cycleId (if Router is silent/broken)
    receive(msg: AdminFailCycle) {
        require(sender() == self.ownerAddress, "UNAUTHORIZED");
        let metaOpt: CycleMeta? = self.cycleMeta.get(msg.cycleId);
        if (metaOpt != null) {
            let meta: CycleMeta = metaOpt!!;
            if (meta.failed == 0) {
                self.pendingBpsTotal -= meta.bps;
                if (self.pendingBpsTotal < 0) { self.pendingBpsTotal = 0; }
                meta.failed = 1;
                self.cycleMeta.set(msg.cycleId, meta);
                self.cycleResults.set(msg.cycleId, CycleResult{ usdtSwapped: 0, tonReceived: 0 });
            }
        }
        self.retryCount = 0; // reset backoff to not interfere with new EXEC
        // Return incoming gas to the admin
        let rv: Int = context().value;
        if (rv > 0) {
            send(SendParameters{ to: sender(), value: rv, mode: SendIgnoreErrors });
        }
    }

    receive(msg: Excesses) { // Gas remainder from jetton wallet
        // Do nothing, just accept the message to avoid a crash.
    }

    receive(msg: PtonTonTransfer) { // TON delivery from pTON wallet
        // Parse cycleId from the forward_payload passed through by STON.fi
        let s: Slice = msg.forwardPayload;
        // STON.fi always puts the payload in a reference
        require(s.loadUint(1) == 1, "custom payload must be in ref");
        let cp: Slice = s.loadRef().beginParse();
        let cycleId: Int = cp.loadUint(32);

        // Commit successful cycle: distribution to "sold" units
        let meta: CycleMeta = self.cycleMeta.get(cycleId)!!;
        require(meta.failed == 0, "cycle failed");
        let sold: Int = meta.amountToSwap;
        require(sold > 0, "bad sold amount");

        // 1) TON-per-ACTIVE-USDT index (at snapshot time)
        //    Δ = R_i / T_i, where T_i = meta.unitsAtSwap
        let unitsAtSwap: Int = meta.unitsAtSwap;
        require(unitsAtSwap > 0, "bad unitsAtSwap");
        self.accTonPerActiveUnit += (msg.tonAmount * SCALE) / unitsAtSwap;
        self.tonReceivedTotal += msg.tonAmount;

        // 2) Commit "sale" of the pool (only now!)
        self.consumptionIndex += (meta.bps * SCALE);
        self.totalActiveUsdt -= sold;
        if (self.totalActiveUsdt < 0) { self.totalActiveUsdt = 0; }

        // 3) Remove pending reservation
        self.pendingBpsTotal -= meta.bps;
        if (self.pendingBpsTotal < 0) { self.pendingBpsTotal = 0; }

        // 4) UI result
        self.cycleResults.set(cycleId, CycleResult{
            usdtSwapped: sold,
            tonReceived: msg.tonAmount
        });
    }

    //
    // --- Receive Function (Internal Message) ---
    //
    receive(msg: ExecuteSwap) {
        // onlyOwner
        let caller: Address = sender();
        require(caller == self.ownerAddress, "UNAUTHORIZED");
        require(msg.bps > 0 && msg.bps <= 10000, "bps out of range");
        if (self.totalActiveUsdt < MIN_SWAP_THRESHOLD) { throw(ERROR_NOT_ENOUGH_FUNDS_FOR_SWAP); }

        // 4. Rate Limiting
        let ts: Int = now();
        if (self.retryCount >= 3 && (ts - self.lastAttempt < 600)) { // 10 minutes
        let rvRate: Int = context().value;
        if (rvRate > 0) {
            send(SendParameters{
                to: caller,
                value: rvRate,
                mode: SendIgnoreErrors
            });
        }
            return; // Too many recent attempts, wait
        }
        if (self.retryCount >= 3 && (ts - self.lastAttempt >= 600)) {
            self.retryCount = 0; // Reset after cooldown
        }
        self.retryCount += 1;
        self.lastAttempt = ts;

        // 5. Prepare for swap (pending reservation)
        let cid: Int = self.nextCycleId;
        self.nextCycleId += 1;

        let unitsAtSwap: Int = self.totalActiveUsdt; // snapshot BEFORE sale
        let amountToSwap: Int = (unitsAtSwap * msg.bps) / 10000;
        if (amountToSwap < MIN_SWAP_THRESHOLD) { throw(ERROR_NOT_ENOUGH_FUNDS_FOR_SWAP); }
        // write cycle metadata
        self.cycleMeta.set(cid, CycleMeta{
            unitsAtSwap: unitsAtSwap,
            amountToSwap: amountToSwap,
            bps: msg.bps,
            failed: 0
        });
        // reserve share to prevent withdrawing "sellable" portion before commit
        self.pendingBpsTotal += msg.bps;
        require(self.pendingBpsTotal <= 10000, "pending > 100%");

     let requiredGasExec: Int = JETTON_TRANSFER_GAS;
     require(context().value >= requiredGasExec, "Not enough TON for swap gas");

        // 6. Build the swap message and send it to our jUSDT wallet
        send(SendParameters{
            to: self.dcaWalletAddress,
            value: JETTON_TRANSFER_GAS,
            mode: SendPayFwdFeesSeparately + SendIgnoreErrors,
            body: self.buildSwapMessage(amountToSwap, cid, msg.minTonOut)
        });

     if (context().value > requiredGasExec) {
         let refundExec: Int = context().value - requiredGasExec;
         if (refundExec > 0) {
             send(SendParameters{
                 to: caller,
                 value: refundExec,
                 mode: SendIgnoreErrors
             });
         }
     }

        // UI: temporarily save usdtSwapped, TON will come later
        self.cycleResults.set(cid, CycleResult{ usdtSwapped: amountToSwap, tonReceived: 0 });
    }


    //
    // --- Bounced Message Handler ---
    //

    bounced(src: Slice) {
        // Handles the bounce of the `jetton_transfer` message sent to our wallet to initiate the swap.
        if (self.retryCount > 0) {
            self.retryCount -= 1;
        }
    }

    // --- Helper: build the payload strictly through message/struct from docs ---
    fun buildSwapMessage(amount: Int, cycleId: Int, minTonOut: Int): Cell {
      let cp: Cell = beginCell().storeUint(cycleId, 32).endCell();
      let forwardPayload = StonfiSwap{
        otherTokenWallet: self.proxyTonWalletAddress,
        refundAddress: myAddress(),
        excessesAddress: myAddress(),
        deadline: now() + 600,
        additionalData: SwapAdditionalData{
          minOut: minTonOut,
          receiverAddress: myAddress(),
          // important: since we pass customPayload, we must include gas for the callback
          fwdGas: FWD_GAS_IN_BODY,
          customPayload: cp,
          // leave the rest as default (refundFwdGas=0, refFee=10, referralAddress=null)
        }
      };

      return tokenTransfer(
        self.routerAddress,
        myAddress(),
        amount,
        FWD_GAS_IN_BODY,         // see forward gas in Router docs
        forwardPayload.toCell(),  // encoder will set Maybe-bits automatically
        0
      );
    }

    //
    // --- Getters ---
    //
    fun _settleUser(u: Address) {
        // Write off the "sold" share based on the committed consumptionIndex
        let lastIdxOpt: Int? = self.userConsPaid.get(u);
        let lastIdx: Int = (lastIdxOpt == null) ? self.consumptionIndex : lastIdxOpt!!;
        let curIdx: Int = self.consumptionIndex;
        if (curIdx > lastIdx) {
            let balOpt: Int? = self.activeBalances.get(u);
            if (balOpt != null) {
                let bal: Int = balOpt!!;
                // consumed = bal * (curIdx - lastIdx) / (SCALE * 10000)
                let consumed: Int = (bal * (curIdx - lastIdx)) / SCALE / 10000;
                if (consumed > 0) {
                    let nb: Int = bal - consumed;
                    self.activeBalances.set(u, nb == 0 ? null : nb);
                }
            }
            self.userConsPaid.set(u, curIdx);
        }
    }

    // Accrue user rewards based on "active" index without transfers
    fun _accrueReward(u: Address) {
        let bal: Int = (self.activeBalances.get(u) == null) ? 0 : self.activeBalances.get(u)!!;
        if (bal <= 0) {
            // still sync the base
            self.userAccActivePaid.set(u, self.accTonPerActiveUnit);
            return;
        }
        let paidOpt: Int? = self.userAccActivePaid.get(u);
        let paid: Int = (paidOpt == null) ? self.accTonPerActiveUnit : paidOpt!!;
        let delta: Int = self.accTonPerActiveUnit - paid;
        if (delta > 0) {
            let curBuf: Int = (self.userPendingTonScaled.get(u) == null) ? 0 : self.userPendingTonScaled.get(u)!!;
            self.userPendingTonScaled.set(u, curBuf + bal * delta); // TON*SCALE
        }
        self.userAccActivePaid.set(u, self.accTonPerActiveUnit);
    }
    
    get fun get_user_data(user: Address): Int {
        let vOpt: Int? = self.activeBalances.get(user);
        return (vOpt == null) ? 0 : vOpt!!;
    }

    get fun getPoolData(): PoolData {
        return PoolData{
            totalActiveUsdt: self.totalActiveUsdt,
            nextCycleId: self.nextCycleId
        };
    }

    // --- NEW: aggregated pool summary ---
    get fun getPoolStats(): PoolStats {
    // Estimate of unclaimed user TON: total received,
    // minus paid to users, minus withdrawn platform fees,
    // minus accrued but not yet withdrawn platform fees.
        let userUnclaimedEst: Int =
            self.tonReceivedTotal
            - self.tonPaidToUsersTotal
            - self.platformFeesWithdrawnTotal
            - self.platformFeesAccruedTon;
        return PoolStats{
            totalActiveUsdt: self.totalActiveUsdt,
            pendingBpsTotal: self.pendingBpsTotal,
            consumptionIndex: self.consumptionIndex,
            accTonPerActiveUnit: self.accTonPerActiveUnit,
            tonReceivedTotal: self.tonReceivedTotal,
            tonPaidToUsersTotal: self.tonPaidToUsersTotal,
            platformFeesAccruedTon: self.platformFeesAccruedTon,
            platformFeesWithdrawnTotal: self.platformFeesWithdrawnTotal,
            tonUserUnclaimedEstimate: userUnclaimedEst,
            contractTonBalance: myBalance(),
            nextCycleId: self.nextCycleId
        };
    }

    get fun getCycleInfo(cid: Int): CycleResult {
        let result: CycleResult? = self.cycleResults.get(cid);
        if (result == null) {
            return CycleResult{ usdtSwapped: 0, tonReceived: 0 };
        }
        return result!!;
    }

    // --- NEW: status of a specific swap ---
    get fun getCycleStatus(cid: Int): CycleStatus {
        let metaOpt: CycleMeta? = self.cycleMeta.get(cid);
        if (metaOpt == null) {
            return CycleStatus{
                exists: 0, pending: 0, failed: 0,
                unitsAtSwap: 0, amountToSwap: 0, bps: 0,
                usdtSwapped: 0, tonReceived: 0
            };
        }
        let meta: CycleMeta = metaOpt!!;
        let resOpt: CycleResult? = self.cycleResults.get(cid);
        let res: CycleResult = (resOpt == null) ? CycleResult{ usdtSwapped: 0, tonReceived: 0 } : resOpt!!;
        // pending: meta exists, not failed, and tonReceived == 0
        let isPending: Int = (meta.failed == 0 && res.tonReceived == 0) ? 1 : 0;
        return CycleStatus{
            exists: 1,
            pending: isPending,
            failed: meta.failed,
            unitsAtSwap: meta.unitsAtSwap,
            amountToSwap: meta.amountToSwap,
            bps: meta.bps,
            usdtSwapped: res.usdtSwapped,
            tonReceived: res.tonReceived
        };
    }

    get fun getConfigData(): ConfigData {
        return ConfigData{
            ownerAddress: self.ownerAddress,
            ownerPublicKey: self.ownerPublicKey,
            routerAddress: self.routerAddress,
            proxyTonWalletAddress: self.proxyTonWalletAddress,
            jusdtMasterAddress: self.jusdtMasterAddress,
            dcaWalletAddress: self.dcaWalletAddress,
            feeAddress: self.feeAddress,
            platformFeeBps: self.platformFeeBps
        };
    }

    // --- NEW: detailed user view ---
    get fun getUserView(user: Address): UserView {
        // current active balance
        let bal: Int = (self.activeBalances.get(user) == null) ? 0 : self.activeBalances.get(user)!!;
        // how much will be "cut" by the already committed consumptionIndex
        let lastIdx: Int = (self.userConsPaid.get(user) == null) ? self.consumptionIndex : self.userConsPaid.get(user)!!;
        let consumed: Int = (bal * (self.consumptionIndex - lastIdx)) / SCALE / 10000;
        if (consumed < 0) { consumed = 0; }
        let afterSettle: Int = (bal > consumed) ? (bal - consumed) : 0;
        // withdrawal limit now (pending reservation)
        let allowedBps: Int = 10000 - self.pendingBpsTotal;
        let withdrawNow: Int = (afterSettle * (allowedBps < 0 ? 0 : allowedBps)) / 10000;
        // claim without fee = buffer + fresh index delta * current active balance
        let paidAcc: Int = (self.userAccActivePaid.get(user) == null) ? self.accTonPerActiveUnit : self.userAccActivePaid.get(user)!!;
        let deltaAcc: Int = self.accTonPerActiveUnit - paidAcc;
        let bufScaled: Int = (self.userPendingTonScaled.get(user) == null) ? 0 : self.userPendingTonScaled.get(user)!!;
        let pendingScaled: Int = bufScaled + (deltaAcc > 0 ? bal * deltaAcc : 0);
        let pendingGross: Int = pendingScaled / SCALE;
        let pendingAfterFee: Int = pendingGross - (pendingGross * self.platformFeeBps / 10000);
        return UserView{
            usdtActiveNow: bal,
            usdtActiveAfterSettle: afterSettle,
            withdrawableNow: withdrawNow,
            tonPendingGross: pendingGross,
            tonPendingAfterFee: pendingAfterFee,
            lastConsPaid: lastIdx,
            lastAccPaid: paidAcc
        };
    }

    // === Withdraw accumulated platform fees ===
    receive(msg: WithdrawFees) {
        let caller: Address = sender();
        require(caller == self.ownerAddress, "UNAUTHORIZED");
        let amt: Int = self.platformFeesAccruedTon;
        if (amt == 0) { return; }
        self.platformFeesAccruedTon = 0;
        send(SendParameters{
            to: self.feeAddress,
            value: amt,
            mode: SendPayGasSeparately + SendIgnoreErrors
        });
        self.platformFeesWithdrawnTotal += amt;

     let refundFee: Int = context().value;
     if (refundFee > 0) {
         send(SendParameters{
             to: caller,
             value: refundFee,
             mode: SendIgnoreErrors
         });
     }
    }

    // helper: upper estimate of unpaid TON to users
    fun _userUnclaimedEstimate(): Int {
        let est: Int =
            self.tonReceivedTotal
            - self.tonPaidToUsersTotal
            - self.platformFeesWithdrawnTotal
            - self.platformFeesAccruedTon;
        return (est > 0 ? est : 0);
    }

    // helper: calculate available excess to "skim"
    fun _calcSkimExcess(): Int {
        let bal: Int = myBalance();
        let reserve: Int = MIN_RUNTIME_RESERVE;
        let feeLiab: Int = self.platformFeesAccruedTon;
        let userUnclaimed: Int = self._userUnclaimedEstimate();

        let e: Int = bal - reserve - feeLiab - userUnclaimed;
        return (e > 0 ? e : 0);
    }

    // get: check how much can be "skimmed" now
    get fun getSkimExcess(): Int {
        return self._calcSkimExcess();
    }

    // receive: withdraw excess to owner's address
    receive(msg: SkimExcess) {
        require(sender() == self.ownerAddress, "UNAUTHORIZED");

        let amt: Int = self._calcSkimExcess();
        if (amt > 0) {
            send(SendParameters{
                to: self.ownerAddress,
                value: amt,
                mode: SendPayGasSeparately + SendIgnoreErrors
            });
        }

        // return the gas provided in the message to the owner to avoid "fattening" the balance
        let refund: Int = context().value;
        if (refund > 0) {
            send(SendParameters{
                to: sender(),
                value: refund,
                mode: SendIgnoreErrors
            });
        }
    }
}

//
// SECTION 5 — GLOBAL HELPER FUNCTIONS
//

// Factory function for TokenTransfer message
fun tokenTransfer(
    destination: Address,
    responseDestination: Address,
    amount: Int,
    forwardTonAmount: Int,
    forwardPayload: Cell?,
    queryId: Int
): Cell {
    let b: Builder = beginCell()
        .storeUint(OP_JETTON_TRANSFER, 32)
        .storeUint(queryId, 64)
        .storeCoins(amount)
        .storeAddress(destination)
        .storeAddress(responseDestination)
        .storeMaybeRef(null)          // custom_payload:(Maybe ^Cell)
        .storeCoins(forwardTonAmount);

    // forward_payload:(Either Cell ^Cell) — always send as ^Cell
    b = b.storeBit(true)
         .storeRef(forwardPayload == null ? beginCell().endCell() : forwardPayload!!);
    return b.endCell();
}