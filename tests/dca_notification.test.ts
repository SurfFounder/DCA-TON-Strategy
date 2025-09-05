// tests/dca_pool_full_t74.test.ts
import {
  Blockchain,
  SandboxContract,
  TreasuryContract,
  prettyLogTransactions,
  printTransactionFees,
} from '@ton-community/sandbox';
import { Address, beginCell, Cell, toNano, SendMode } from 'ton-core';
import { DCA_Pool, DCA_PoolConfig } from '../wrappers/DcaPool';
import { compile } from '@ton-community/blueprint';

const OP = {
  jetton_transfer_notification: 0x7362d09c,
};

describe('DCA_Pool (full TEP-74 notification)', () => {
  let code: Cell;
  let bc: Blockchain;
  let deployer: SandboxContract<TreasuryContract>;
  let user: SandboxContract<TreasuryContract>;
  let pool: SandboxContract<DCA_Pool>;

  // Mocks
  const MOCK = Address.parse('EQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAM9c');

  beforeAll(async () => {
    code = await compile('DCA_Pool');
  });

  beforeEach(async () => {
    bc = await Blockchain.create();
    bc.verbosity = {
      blockchainLogs: true,
      vmLogs: 'vm_logs', // 'vm_logs_full' если нужно вообще всё
      debugLogs: true,
      print: true,
    };

    deployer = await bc.treasury('deployer');
    user = await bc.treasury('user');

    const cfg: DCA_PoolConfig = {
      owner_address: deployer.address,
      owner_pk: Buffer.alloc(32),
      router_address: MOCK,
      jusdt_master_address: MOCK,
      dca_wallet_address: MOCK,
      fee_address: deployer.address,
      fee_percent: 100, // 1%
    };

    pool = bc.openContract(DCA_Pool.createFromConfig(cfg, code));

    const dep = await pool.sendDeploy(deployer.getSender(), toNano('0.05'));
    prettyLogTransactions(dep.transactions);
    printTransactionFees(dep.transactions);
  });

  it('writes user balance when full TEP-74 body is passed', async () => {
    const amt = 11_000_000n; // 11 jUSDT (6 decimals)
    const fakeJettonWallet = Address.parseFriendly('EQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAM9c').address;

    // forward_payload: tag(16) + user_addr
    const fwd = beginCell()
      .storeUint(0xDEAD, 16)
      .storeAddress(user.address)
      .endCell();

    // Full TEP-74 transfer_notification:
    // op(32) | qid(64) | amount | sender_addr | sender_wallet | fwd_ton_amount
    // | forward_payload: Either (0-inline slice / 1-ref)
    const body = beginCell()
      .storeUint(OP.jetton_transfer_notification, 32)
      .storeUint(1, 64)                 // query_id
      .storeCoins(amt)                  // amount
      .storeAddress(user.address)       // sender_addr (реальный пользователь)
      .storeAddress(fakeJettonWallet)   // sender_wallet (его jetton-кошелёк)
      .storeCoins(toNano('0.05'))       // forward_ton_amount
      .storeBit(0)                      // inline payload
      .storeSlice(fwd.beginParse())
      .endCell();

    const res = await deployer.send({
      to: pool.address,
      value: toNano('0.15'),
      body,
      sendMode: SendMode.PAY_GAS_SEPARATELY,
    });

    prettyLogTransactions(res.transactions);
    printTransactionFees(res.transactions);

    // Convenient log
    for (const tx of res.transactions) {
      const desc: any = tx.description;
      console.log({
        from: tx.inMessage?.info.src?.toString(),
        to: tx.inMessage?.info.dest?.toString(),
        computeExit: desc.computePhase?.exitCode ?? desc.compute_ph?.exit_code,
        actionExit: desc.actionPhase?.resultCode ?? desc.action?.result_code,
        aborted: desc.aborted,
        vmLogs: tx.vmLogs,
        debugLogs: tx.debugLogs,
      });
    }

    // Check that contract processed the message
    expect(res.transactions.length).toBeGreaterThan(0);

    // Get method
    const userActive = await pool.getUserData(user.address);
    expect(userActive).toEqual(amt);               // <-- здесь тест сейчас падает

    const [totActive, nextId] = await pool.getPoolData();
    expect(totActive).toEqual(amt);
    expect(nextId).toBe(0);
  });
});
