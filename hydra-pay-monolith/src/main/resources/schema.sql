create table if not exists accounts (
    id uuid primary key,
    balance numeric(19, 2) not null,
    currency varchar(3) not null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create table if not exists transactions (
    id uuid primary key,
    debit_account_id uuid not null references accounts(id),
    credit_account_id uuid not null references accounts(id),
    amount numeric(19, 2) not null,
    currency varchar(3) not null,
    status varchar(20) not null,
    idempotency_key varchar(80) not null,
    created_at timestamptz not null
);

-- 23/08: indice passou a UNIQUE, simetrico ao distribuido (PROTOCOLO-EXPERIMENTAL.md regra 4).
-- Aqui e INOCUO: o monolito ja nao duplica, porque a idempotencia dele vive em
-- idempotency_keys com unique constraint (medido: 28.509 reenvios, ZERO
-- duplicatas). Mantido para que os dois schemas tenham a mesma restricao e a
-- comparacao nao carregue assimetria de instrumentacao. Custo zero: o indice ja
-- existia. Ver ACHADOS A24.
create unique index if not exists idx_transactions_idempotency_key on transactions(idempotency_key);

create table if not exists ledger_entries (
    id uuid primary key,
    transaction_id uuid not null references transactions(id),
    account_id uuid not null references accounts(id),
    entry_type varchar(10) not null,
    amount numeric(19, 2) not null,
    currency varchar(3) not null,
    created_at timestamptz not null
);

create index if not exists idx_ledger_entries_transaction on ledger_entries(transaction_id);

create table if not exists idempotency_keys (
    id uuid primary key,
    idempotency_key varchar(80) not null unique,
    request_hash varchar(128) not null,
    response_status int,
    response_body text,
    state varchar(20) not null,
    created_at timestamptz not null,
    updated_at timestamptz not null
);

create index if not exists idx_idempotency_state on idempotency_keys(state);
