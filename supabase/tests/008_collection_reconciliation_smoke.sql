-- Dashboard SQL editor, after 008. One confirmed account required.
-- Roll back all fixture changes. Existing data is not intended to change.
begin;
do $$
declare u uuid; item uuid:=gen_random_uuid(); item2 uuid:=gen_random_uuid(); marker text:='Bookcase sync smoke '||gen_random_uuid()::text; n integer; response jsonb;
begin
 select a.id into u from public.users a join auth.users au on au.id=a.id where au.email_confirmed_at is not null limit 1;
 if u is null then raise exception 'Confirmed account required'; end if;
 perform set_config('request.jwt.claim.sub',u::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
 response:=public.bookcase_collection_snapshot(u); n:=jsonb_array_length(response);
 perform public.bookcase_import_local_book(u,item,marker,'Smoke author',null,'unread',now());
 perform public.bookcase_import_local_book(u,item,marker,'Smoke author',null,'unread',now());
 response:=public.bookcase_collection_snapshot(u);
 if jsonb_array_length(response)<>n+1 or not exists(select 1 from jsonb_array_elements(response) e where e->>'id'=item::text and e->>'title'=marker) then raise exception 'Import UUID, metadata or retry failed'; end if;
 perform public.bookcase_import_local_book(u,item2,marker,'Smoke author',null,'unread',now());
 if jsonb_array_length(public.bookcase_collection_snapshot(u))<>n+2 then raise exception 'Intentional duplicate copy failed'; end if;
 -- Simulate later removal (test transaction only). Import must not resurrect it.
 update public.users set books=books-item::text,unassigned_order=array_remove(unassigned_order,item) where id=u;
 begin
  perform public.bookcase_import_local_book(u,item,marker,'Smoke author',null,'unread',now());
  raise exception 'Resurrection was allowed';
 exception when raise_exception then
  if sqlerrm not like 'This import was already completed%' then raise; end if;
 end;
 begin
  perform public.bookcase_collection_snapshot(gen_random_uuid());
  raise exception 'Foreign account snapshot allowed';
 exception when insufficient_privilege then null;
 end;
 raise notice 'PASS: snapshot, import, retry, distinct copies, import receipt and account isolation';
end $$;
select not has_function_privilege('anon','public.bookcase_collection_snapshot(uuid)','EXECUTE') as anon_snapshot_blocked,
 not has_function_privilege('anon','public.bookcase_import_local_book(uuid,uuid,text,text,text,text,timestamptz)','EXECUTE') as anon_import_blocked,
 has_function_privilege('authenticated','public.bookcase_import_local_book(uuid,uuid,text,text,text,text,timestamptz)','EXECUTE') as authenticated_import_allowed,
 not has_table_privilege('authenticated','public.collection_import_receipts','SELECT') as receipt_read_blocked;
rollback;
