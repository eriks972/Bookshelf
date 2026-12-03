-- Phase 4.0: run once in a NEW development project. No existing tables overwritten.
begin;
create table public.books (
 id uuid primary key default gen_random_uuid(),
 title text not null check (length(trim(title)) > 0), subtitle text,
 authors text[] not null default '{}', isbn_10 text, isbn_13 text unique,
 description text, publisher text, publication_date date, page_count integer check (page_count > 0),
 genres text[] not null default '{}', language text, cover_url text,
 open_library_id text, google_books_id text,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 check (isbn_13 is null or isbn_13 ~ '^[0-9]{13}$'),
 check (isbn_10 is null or isbn_10 ~ '^[0-9]{9}[0-9X]$')
);
create table public.users (
 id uuid primary key references auth.users(id) on delete cascade,
 display_name text not null default '', username text unique, avatar_url text,
 books jsonb not null default '{}' check (jsonb_typeof(books) = 'object'),
 shelves uuid[] not null default '{}',
 preferences jsonb not null default '{}' check (jsonb_typeof(preferences) = 'object'),
 unassigned_order uuid[] not null default '{}',
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 version bigint not null default 1
);
create table public.shelves (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references public.users(id) on delete cascade,
 name text not null check (length(trim(name)) > 0),
 books uuid[] not null default '{}',
 appearance jsonb not null default '{}' check (jsonb_typeof(appearance) = 'object'),
 decorations jsonb not null default '[]' check (jsonb_typeof(decorations) = 'array'),
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 version bigint not null default 1
);
create index shelves_user_id_idx on public.shelves(user_id);
create index books_isbn10_idx on public.books(isbn_10);
create schema if not exists bookcase_private;
revoke all on schema bookcase_private from public, anon, authenticated;
create function bookcase_private.touch_record() returns trigger language plpgsql set search_path = '' as $$
begin
 new.updated_at := now();
 if tg_table_name in ('users','shelves') then new.version := old.version + 1; end if;
 return new;
end; $$;
create trigger books_touch before update on public.books for each row execute function bookcase_private.touch_record();
create trigger users_touch before update on public.users for each row execute function bookcase_private.touch_record();
create trigger shelves_touch before update on public.shelves for each row execute function bookcase_private.touch_record();
alter table public.books enable row level security;
alter table public.users enable row level security;
alter table public.shelves enable row level security;
revoke all on public.books, public.users, public.shelves from public, anon, authenticated;
grant select on public.books, public.users, public.shelves to authenticated;
create policy catalog_read on public.books for select to authenticated using (true);
create policy own_profile_read on public.users for select to authenticated using ((select auth.uid()) = id);
create policy own_shelves_read on public.shelves for select to authenticated using ((select auth.uid()) = user_id);
-- No direct writes yet. Later authenticated RPCs will validate references and update arrays atomically.
create function public.bookcase_health() returns text language sql stable security invoker set search_path = '' as $$ select 'bookcase-schema-v1'::text; $$;
revoke all on function public.bookcase_health() from public, anon, authenticated;
grant execute on function public.bookcase_health() to anon, authenticated;
commit;
