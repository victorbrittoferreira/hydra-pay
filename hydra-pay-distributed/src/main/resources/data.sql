-- Active: 1779672455829@@127.0.0.1@5433@hydra_distributed
-- insert into accounts (id, balance, currency, created_at, updated_at)
-- values
--     ('11111111-1111-1111-1111-111111111111', 5000.00, 'BRL', now(), now()),
--     ('22222222-2222-2222-2222-222222222222', 5000.00, 'BRL', now(), now()),
--     ('33333333-3333-3333-3333-333333333333', 5000.00, 'BRL', now(), now()),
--     ('44444444-4444-4444-4444-444444444444', 5000.00, 'BRL', now(), now()),
--     ('55555555-5555-5555-5555-555555555555', 5000.00, 'BRL', now(), now()),
--     ('66666666-6666-6666-6666-666666666666', 5000.00, 'BRL', now(), now()),
--     ('77777777-7777-7777-7777-777777777777', 5000.00, 'BRL', now(), now()),
--     ('88888888-8888-8888-8888-888888888888', 5000.00, 'BRL', now(), now()),
--     ('99999999-9999-9999-9999-999999999999', 5000.00, 'BRL', now(), now())
-- on conflict (id) do nothing;


insert into accounts (id, balance, currency, created_at, updated_at)
select 
    (lpad(seq::text, 8, '0') || '-1111-1111-1111-111111111111')::uuid, -- Conversão explícita adicionada aqui
    100000.00,
    'BRL', 
    now(), 
    now()
from generate_series(1, 50000) as seq
on conflict (id) do nothing;