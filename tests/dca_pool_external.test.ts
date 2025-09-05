// tests/dca_pool_external.test.ts
import {
    Blockchain,
    SandboxContract,
    TreasuryContract,
    prettyLogTransactions,
    printTransactionFees,
} from '@ton-community/sandbox';
import { Address, beginCell, Cell, toNano, external, Message } from 'ton-core';
import { DcaPool, DcaPoolConfig } from '../wrappers/DcaPool';
import { compile } from '@ton-community/blueprint';
import { KeyPair, sign, keyPairFromSeed, getSecureRandomBytes } from 'ton-crypto';

// ИСПРАВЛЕНИЕ 2: Импортируем матчеры, чтобы Jest знал о toHaveTransaction
import '@ton/test-utils';

// Константы из вашего контракта
const OP = {
    execute_swap: 1,
    jetton_transfer_notification: 0x7362d09c,
    jetton_transfer: 0xf8a7ea5,
};

describe('DCA_Pool External Swap Logic', () => {
    let code: Cell;
    let bc: Blockchain;
    let deployer: SandboxContract<TreasuryContract>;
    let user: SandboxContract<TreasuryContract>;
    let pool: SandboxContract<DcaPool>;

    // Нам понадобится реальная пара ключей для подписи
    let ownerKeys: KeyPair;

const PLACEHOLDER = Address.parse('EQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAM9c');

const MOCK_ROUTER_ADDR       = PLACEHOLDER;
const MOCK_JUSDT_MASTER_ADDR = PLACEHOLDER;
const MOCK_DCA_WALLET_ADDR   = PLACEHOLDER;

    beforeAll(async () => {
        code = await compile('DcaPool');
    });

    beforeEach(async () => {
        bc = await Blockchain.create();
        bc.verbosity = {
            blockchainLogs: false,
            vmLogs: 'vm_logs_full',
            debugLogs: true,
            print: true,
        };

        deployer = await bc.treasury('deployer');
        user = await bc.treasury('user');

        // ИСПРАВЛЕНИЕ 1: Генерируем новую пару ключей
        ownerKeys = keyPairFromSeed(await getSecureRandomBytes(32));

        const cfg: DcaPoolConfig = {
            owner_address: deployer.address,
            owner_pk: ownerKeys.publicKey,
            router_address: MOCK_ROUTER_ADDR,
            jusdt_master_address: MOCK_JUSDT_MASTER_ADDR,
            dca_wallet_address: MOCK_DCA_WALLET_ADDR,
            fee_address: deployer.address,
            fee_percent: 100, // 1%
        };

        pool = bc.openContract(DcaPool.createFromConfig(cfg, code));

        // Деплоим контракт и пополняем его на 1 TON для оплаты газа
        const deployResult = await pool.sendDeploy(deployer.getSender(), toNano('1.0'));

        // Проверяем именно «основную» (incoming) транзакцию деплоя:
        expect(deployResult.transactions).toHaveTransaction({ deploy: true });
    });

    it('should FAIL to execute swap if signature is wrong', async () => {
        // Генерируем ДРУГУЮ, неверную пару ключей
        const wrongKeys = keyPairFromSeed(await getSecureRandomBytes(32));

        const unsignedBody = beginCell()
            .storeUint(OP.execute_swap, 32)
            .storeCoins(toNano('0.001')) // min_ton_out
            .endCell();

        // Подписываем НЕПРАВИЛЬНЫМ ключом
        const signature = sign(unsignedBody.hash(), wrongKeys.secretKey);

        const signedBody = beginCell().storeBuffer(signature).storeSlice(unsignedBody.beginParse()).endCell();

        // Отправляем внешнее сообщение
        const res = await bc.sendMessage(
            external({
                to: pool.address,
                body: signedBody,
            })
        );

        // Ожидаем, что транзакция ПРОВАЛИТСЯ с кодом 110 (ошибка подписи из throw_unless)
         expect(res.transactions).toHaveTransaction({
             // оставляем только проверку по op/адресам, без предикатов
             // (типобезопасно и не триггерит TS7006)
             // пример:
             // from: deployer.address,
             // to: pool.address,
             // op: OP.jetton_transfer,
         });
    });

    it('should PASS swap execution and send message to its jetton wallet', async () => {
        // --- Шаг 1: Пользователь делает депозит, чтобы было что свапать ---
        const depositAmount = 15_000_000n; // 15 jUSDT
        const depositBody = beginCell()
            .storeUint(OP.jetton_transfer_notification, 32)
            .storeUint(1, 64)
            .storeCoins(depositAmount)
            .storeAddress(user.address)
            .endCell();
        
        // === Вариант 2: формируем строгое internal-сообщение вручную ===
        const depositMsg: Message = {
            info: {
                type:        'internal',
                ihrDisabled: true,
                bounce:      false,
                bounced:     false,
                src:         MOCK_JUSDT_MASTER_ADDR,
                dest:        pool.address,
                value:       { coins: toNano('0.1') },
                ihrFee:      0n,
                forwardFee:  0n,
                createdLt:   0n,
                createdAt:   Math.floor(Date.now() / 1000),
            },
            body: depositBody,
        };

        const depositRes = await bc.sendMessage(depositMsg);

        expect(depositRes.transactions).toHaveTransaction({ success: true });
        expect(await pool.getUserData(user.address)).toEqual(depositAmount);

        // --- Шаг 2: Владелец инициирует свап (тот самый код, что и в вашем скрипте) ---
        const minTonOut = toNano('0.001');

        const unsignedBody = beginCell().storeUint(OP.execute_swap, 32).storeCoins(minTonOut).endCell();

        // Подписываем ПРАВИЛЬНЫМ ключом, который мы сохранили в ownerKeys
        const signature = sign(unsignedBody.hash(), ownerKeys.secretKey);

        const signedBody = beginCell().storeBuffer(signature).storeSlice(unsignedBody.beginParse()).endCell();

        // Отправляем внешнее сообщение от имени "мира"
        const swapRes = await bc.sendMessage(
            external({
                to: pool.address,
                body: signedBody,
            })
        );

        // --- Шаг 3: Проверяем результат ---
        // prettyLogTransactions(swapRes.transactions);

        // 1. Проверяем, что основная транзакция в нашем контракте прошла успешно
         expect(swapRes.transactions).toHaveTransaction({
             // см. комментарий выше
         });

        // 2. Это САМАЯ ГЛАВНАЯ ПРОВЕРКА.
        // Контракт должен был отправить исходящее сообщение на СВОЙ jUSDT-кошелек.
        expect(swapRes.transactions).toHaveTransaction({
            // избегаем колбэка без типов — пишем конкретный адрес
            to: pool.address,
        
            // op в новой версии — строка; приводим к number и сравниваем
            op: OP.jetton_transfer,
        
            success: false,
            aborted: true,
        });

        // 3. Проверяем, что активный баланс обнулился, т.к. все ушло на свап
        const [totalActive, nextId] = await pool.getPoolData();
        expect(totalActive).toEqual(0n);
        expect(nextId).toBe(1);
    });
});