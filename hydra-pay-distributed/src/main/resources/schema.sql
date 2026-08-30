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
    created_at timestamptz not null,
    updated_at timestamptz not null
);

-- 23/08: indice passou a UNIQUE. Rede de seguranca de ultimo instante contra
-- pagamento duplicado -- ver ACHADOS A24.
--
-- MOTIVO, medido em 22/08: com reenvio de requisicoes ACEITAS apos 300s, o
-- distribuido produziu 21.547 pagamentos DUPLICADOS e R$ 4.909.730,87 movidos
-- indevidamente. O monolito, mesmo estimulo, deu ZERO -- a idempotencia dele
-- vive numa linha de banco que nao e despejada. Aqui ela vive so no Redis, que
-- despejou 652.019 chaves no mesmo run.
--
-- CUSTO: zero. O indice JA EXISTIA (67 MB, com UMA varredura em 900 mil
-- transacoes -- vestigio da dupla escrita removida). Torna-lo unique nao ocupa
-- byte adicional.
--
-- O QUE ELE FAZ: o insert duplicado falha no ledger com
-- DataIntegrityViolationException, e o dinheiro NAO se move duas vezes.
-- O QUE ELE NAO FAZ: nao evita o trabalho duplicado (as contas ja foram
-- travadas) nem devolve a resposta original ao cliente. E a versao barata --
-- impede o prejuizo, nao o desperdicio.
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
