import {
    Address,
    beginCell,
    Cell,
    Contract,
    contractAddress,
    ContractProvider,
    Sender,
    SendMode,
    Dictionary,
    toNano,
} from 'ton-core';

// 1. Contract configuration type definition
export type DCA_PoolConfig = {
    owner_address: Address;
    owner_pk: Buffer;
    router_address: Address;
    jusdt_master_address: Address;
    dca_wallet_address: Address;
    fee_address: Address;
    fee_percent: number; // e.g., 100 for 1%
};

// 2. Helper to pack configuration into a Cell
export function DCA_PoolConfigToCell(config: DCA_PoolConfig): Cell {
    const refCell = beginCell()
        .storeAddress(config.jusdt_master_address)
        .storeAddress(config.dca_wallet_address)
        .storeAddress(config.fee_address)
        .endCell();

    return beginCell()
        .storeAddress(config.owner_address)
        .storeBuffer(config.owner_pk, 32) // public key
        .storeAddress(config.router_address)
        .storeUint(config.fee_percent, 16)
        .storeRef(refCell)
        .endCell();
}

export class DCA_Pool implements Contract {
    constructor(
        readonly address: Address,
        readonly init?: { code: Cell; data: Cell },
    ) {}

    // 3. Static method to create contract instance from config
    //    This is where the key error was.
    static createFromConfig(config: DCA_PoolConfig, code: Cell, workchain = 0) {
        // Pack config into cell
        const configCell = DCA_PoolConfigToCell(config);

        // --- FIX ---
        // Create initial pool state exactly as expected by `pack_pool` in FunC.
        // pack_pool(int next_id, cell act, int tot_act, cell swap_pools, cell cycles)
        const poolCell = beginCell()
            .storeUint(0, 32) // next_cycle_id = 0
            .storeDict(Dictionary.empty(Dictionary.Keys.BigUint(256), Dictionary.Values.Cell())) // active_balances = {}
            .storeCoins(0) // total_active_usdt = 0
            .storeDict(Dictionary.empty(Dictionary.Keys.Uint(32), Dictionary.Values.Cell())) // swapping_pools = {}
            .storeDict(Dictionary.empty(Dictionary.Keys.Uint(32), Dictionary.Values.Cell())) // cycle_results = {}
            .endCell();

        // Build final storage data cell
        const data = beginCell().storeRef(configCell).storeRef(poolCell).endCell();
        const init = { code, data };
        return new DCA_Pool(contractAddress(workchain, init), init);
    }

    // 4. Method to send deploy transaction
    async sendDeploy(provider: ContractProvider, via: Sender, value: bigint) {
        await provider.internal(via, {
            value,
            sendMode: SendMode.PAY_GAS_SEPARATELY,
            body: beginCell().endCell(),
        });
    }

    // 5. GET methods to read contract data
    async getUserData(provider: ContractProvider, user: Address): Promise<bigint> {
        // `get_user_data` expects `slice` with user address
        const arg = beginCell().storeAddress(user).endCell();
        const { stack } = await provider.get('get_user_data', [{ type: 'slice', cell: arg }]);
        return stack.readBigNumber();
    }

    async getPoolData(provider: ContractProvider): Promise<[bigint, number]> {
        const { stack } = await provider.get('getPoolData', []);
        const totalActiveUsdt = stack.readBigNumber();
        const nextCycleId = stack.readNumber();
        return [totalActiveUsdt, nextCycleId];
    }

    async getCycleInfo(provider: ContractProvider, cycleId: number): Promise<[bigint, bigint]> {
        const { stack } = await provider.get('get_cycle_info', [{ type: 'int', value: BigInt(cycleId) }]);
        const usdtAmount = stack.readBigNumber();
        const tonAmount = stack.readBigNumber();
        return [usdtAmount, tonAmount];
    }
    
    async getConfigData(provider: ContractProvider) {
        const { stack } = await provider.get('getConfigData', []);
        return {
            owner_address: stack.readAddress(),
            owner_pk: stack.readBigNumber(),
            router_address: stack.readAddress(),
            jusdt_master_address: stack.readAddress(),
            dca_wallet_address: stack.readAddress(),
            fee_address: stack.readAddress(),
            fee_percent: stack.readNumber(),
        };
    }

}export { DCA_Pool as DcaPool };
export type DcaPoolConfig = DCA_PoolConfig;
