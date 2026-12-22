-- Contact form messages (drivemetrik.com/contact.html -> /api/contact).
-- Written only by the server with the service key. RLS on with NO policies, so the public/anon key cannot read or write it.
create table if not exists public.contact_requests (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  name text not null check (char_length(name) between 1 and 100),
  shop_name text check (char_length(shop_name) <= 120),
  email text not null check (char_length(email) between 3 and 160),
  phone text check (char_length(phone) <= 40),
  topic text not null default 'other' check (topic in ('sales','support','billing','other')),
  message text not null check (char_length(message) between 1 and 4000),
  page text check (char_length(page) <= 200),
  sender_hash text,
  status text not null default 'new' check (status in ('new','replied','closed')),
  owner_note text
);
create index if not exists contact_requests_created_idx on public.contact_requests (created_at desc);
create index if not exists contact_requests_sender_idx on public.contact_requests (sender_hash, created_at);
alter table public.contact_requests enable row level security;
revoke all on public.contact_requests from anon, authenticated;
-- Rollback: drop table public.contact_requests;
