// tests/dca_pool.spec.ts
import {
  Blockchain,
  SandboxContract,
  TreasuryContract,
  prettyLogTransactions,
  printTransactionFees,
  internal,
} from '@ton-community/sandbox';
import '@ton-community/test-utils';
import { Address, beginCell, Cell, SendMode, toNano } from 'ton-core';
import { compile } from '@ton-community/blueprint';
import { DcaPool, DcaPoolConfig } from '../wrappers/DcaPool';

const OP = {
    jetton_transfer_notification: 0x7362d09c,
};

describe('DcaPool', () => {
  let code: Cell;
  let bc: Blockchain;
  let owner: SandboxContract<TreasuryContract>;
  let user: SandboxContract<TreasuryContract>;
  let senderJettonWallet: SandboxContract<TreasuryContract>;
  let router: SandboxContract<TreasuryContract>;
  let pool: SandboxContract<DcaPool>;

  const MOCK = Address.parse('EQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAM9c');

  beforeAll(async () => {
    code = await compile('DcaPool');
  });

  beforeEach(async () => {
    bc = await Blockchain.create();
    bc.verbosity = { blockchainLogs: true, vmLogs: 'vm_logs', debugLogs: true, print: true };

    owner = await bc.treasury('owner');
    user = await bc.treasury('user');
    senderJettonWallet = await bc.treasury('dcaWallet'); // sender() in notification
    router = await bc.treasury('router');

    const cfg: DcaPoolConfig = {
      owner_address: owner.address,
      owner_pk: Buffer.alloc(32), // if testing ExecuteSwap - use real pubkey here
      router_address: router.address,
      jusdt_master_address: MOCK,
      dca_wallet_address: senderJettonWallet.address,
      fee_address: owner.address,
      fee_percent: 100, // 1%
    };

    pool = bc.openContract(DcaPool.createFromConfig(cfg, code));

    const dep = await pool.sendDeploy(owner.getSender(), toNano('0.05'));
    prettyLogTransactions(dep.transactions);
    printTransactionFees(dep.transactions);
  });

  it('updates user balance on jetton_transfer_notification', async () => {
    const amt = 10_000000n; 

    // Correct Jetton transfer_notification (op, query_id, amount, sender, ^payload)
    const notif = beginCell()
      .storeUint(OP.jetton_transfer_notification, 32)
      .storeUint(0, 64)
      .storeCoins(10_000000n) // 10 jUSDT (6 decimals)
      .storeAddress(user.address)  // sender's jetton wallet address
      .storeRef(beginCell().endCell())         // пустой payload
      .endCell();

    // IMPORTANT: message is sent by jetton wallet (msg.sender == JW), not user
    const res = await bc.sendMessage(internal({
      from: senderJettonWallet.address,
      to: pool.address,
      value: toNano('0.1'),
      body: notif,
    }));

    prettyLogTransactions(res.transactions);
    printTransactionFees(res.transactions);

    const userActive = await pool.getUserData(user.address);
    expect(userActive).toEqual(amt);

    const [totalActiveUsdt, nextCycleId] = await pool.getPoolData();
    expect(totalActiveUsdt).toEqual(amt);
    expect(nextCycleId).toBe(0);
  });
});
