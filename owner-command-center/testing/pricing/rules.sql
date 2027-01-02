-- Database rules for pricing, permissions and PIN sessions. Local throwaway database only.
\set ON_ERROR_STOP 0
\t on
\a
create table if not exists t_res(n int generated always as identity, ok boolean, name text);
grant all on t_res to authenticated;
create or replace function t(ok boolean, name text) returns void language sql security definer as $$ insert into t_res(ok,name) values (coalesce(ok,false),name) $$;
create or replace function fails(q text, pat text) returns boolean language plpgsql as $$ begin execute q; return false; exception when others then return sqlerrm ~ pat; end $$;
create or replace function u(n text) returns uuid language sql immutable as $$ select ('00000000-0000-4000-8000-0000000000'||n)::uuid $$;
create or replace function login(n text, ses text) returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub',u(n),'session_id',u(ses),'role','authenticated')::text, false) $$;
insert into auth.users(id,email) select u(x), x||'@t.test' from unnest(array['a1','a2','a3','a4','a5','b1']) x;
insert into shops(id,name,tax_rate_pct,subscription_plan,subscription_status) values(u('01'),'A',8.25,'business','active'),(u('02'),'B',8.25,'business','active');
insert into employees(user_id,shop_id,role,active) values(u('a1'),u('01'),'shop_owner',true),(u('a2'),u('01'),'technician',true),(u('a3'),u('01'),'cashier',true),(u('a4'),u('01'),'accountant',true),(u('a5'),u('01'),'manager',true),(u('b1'),u('02'),'shop_owner',true);
insert into customers(id,shop_id,name) values(u('c1'),u('01'),'Ann'),(u('c2'),u('02'),'Bob'); insert into vehicles(id,shop_id,owner_id,year,make,model) values(u('d1'),u('01'),u('c1'),2015,'Chevrolet','Tahoe'),(u('d2'),u('02'),u('c2'),2015,'Ford','F-150');
insert into jobs(id,shop_id,customer_id,vehicle_id,status,job_number) values(u('e1'),u('01'),u('c1'),u('d1'),'In Progress','J1'),(u('e2'),u('02'),u('c2'),u('d2'),'In Progress','J2');
set role authenticated;
select login('a1','51');
select shop_records_save(jsonb_build_array(
 jsonb_build_object('kind','settings','id','serviceCatalog','data','{"v":[{"id":"S1","name":"Oil change","type":"package","basePrice":79.99,"includedQty":5,"overagePrice":9.99},{"id":"S2","name":"Front pads","type":"service","partsPrice":65,"partsCost":30,"laborHours":1}]}'::jsonb),
 jsonb_build_object('kind','settings','id','pricing','data','{"v":{"rates":[{"id":"standard","name":"Standard","rate":120}]}}'::jsonb),
 jsonb_build_object('kind','employees','id','7','data','{"name":"Tess Tech","role":"Technician","pin":"1234","_id":"n"}'::jsonb),
 jsonb_build_object('kind','employees','id','8','data','{"name":"Manny","role":"General Manager","pin":"5678","_id":"n"}'::jsonb),
 jsonb_build_object('kind','employees','id','managerPin','data','{"pin":"4321"}'::jsonb))) is not null;
insert into inventory_items(id,shop_id,name,sell_price,stock) values(u('f1'),u('01'),'Filter A',12,9);
update inventory_items set cost=5 where id=u('f1');
select t((select count(*) from price_changes where scope='inventory' and field='cost')=1,'Cost change is recorded');
-- job lines
select t(job_items_save(u('e1'),'[{"label":"Oil change","kind":"service","price":79.99,"detail":{"qty":1,"unit":79.99,"ref":{"t":"svc","id":"S1"}}},{"label":"Filter A","kind":"part","price":24,"detail":{"qty":2,"unit":12,"ref":{"t":"inv","id":"00000000-0000-4000-8000-0000000000f1"}}},{"label":"Pads labor","kind":"labor","price":180,"detail":{"hours":1.5,"rate":120,"ref":{"t":"svc","id":"S2"}}}]')->>'rev'='1','Job lines saved with details');
select t((select sum(cost) from job_line_costs)=10,'Cost filled from inventory (2 x 5.00)');
select t(fails($$select job_items_save(u('e1'),'[{"label":"X","kind":"part","price":20,"detail":{"qty":2,"unit":12}}]')$$,'does not add up'),'A total that does not match quantity x price is refused');
select t(fails($$select job_items_save(u('e1'),'[{"label":"X","kind":"part","price":-5}]')$$,'Check the name and price'),'Negative price refused');
select job_items_save(u('e1'),'[{"label":"Oil change","kind":"service","price":69.99,"detail":{"qty":1,"unit":69.99,"reason":"Regular customer","ref":{"t":"svc","id":"S1"}}},{"label":"Filter A","kind":"part","price":24,"detail":{"qty":2,"unit":12,"ref":{"t":"inv","id":"00000000-0000-4000-8000-0000000000f1"}}},{"label":"Pads labor","kind":"labor","price":180,"detail":{"hours":1.5,"rate":120,"ref":{"t":"svc","id":"S2"}}}]') is not null;
select t((select count(*) from price_changes where scope='job' and old_value='79.99' and new_value='69.99' and reason='Regular customer')=1,'Job price change recorded: old, new, who, why');
select t((select data->'v'->0->>'basePrice' from shop_records where id='serviceCatalog')='79.99','Job-only change leaves the saved price alone');
select t(fails($$select job_items_save(u('e1'),'[]',1)$$,'changed this job first'),'A stale copy cannot overwrite a newer one');
select t(fails($$select job_items_save(u('e2'),'[]')$$,'Job not found'),'Other shop''s job cannot be touched');
-- technician account
select login('a2','52');
select t(shop_my_perms()->>'job_price'='false' and shop_my_perms()->>'view_cost'='false','Technician: no price or cost permission by default');
select t((select count(*) from job_line_costs)=0 and job_costs()='{}' and inventory_costs()='{}','Technician cannot read costs');
select t(fails($$select cost from inventory_items$$,'permission denied'),'Technician cannot read the cost column directly');
select t(fails($$update inventory_items set sell_price=1 where id=u('f1')$$,'cannot change saved prices'),'Technician cannot change an inventory price');
select t(fails($$update job_line_items set price=1$$,'permission denied'),'Nobody writes job lines around the checks');
select t(fails($$select job_items_save(u('e1'),'[{"label":"Oil change","kind":"service","price":10,"detail":{"qty":1,"unit":10}}]')$$,'cannot set the price'),'Technician cannot lower a job price');
select t(fails($$select job_items_save(u('e1'),'[{"label":"Made up","kind":"part","price":10}]')$$,'cannot set the price'),'Technician cannot add an unpriced custom line');
select t(job_items_save(u('e1'),'[{"label":"Oil change","kind":"service","price":69.99,"detail":{"qty":1,"unit":69.99}},{"label":"Filter A","kind":"part","price":36,"detail":{"qty":3,"unit":12,"ref":{"t":"inv","id":"00000000-0000-4000-8000-0000000000f1"}}},{"label":"Pads labor","kind":"labor","price":180,"detail":{"hours":1.5,"rate":120}}]') is not null,'Technician can change a quantity at the set price');
select t(fails($$select shop_records_save('[{"kind":"settings","id":"serviceCatalog","rev":1,"data":{"v":[]}}]')$$,'owner or a manager'),'Technician cannot change the price list');
select t((select count(*) from price_changes)=0,'Technician cannot read the price history');
-- costs kept although the technician never saw them
select login('a1','51');
select t((select sum(cost) from job_line_costs)=15,'Cost kept and scaled (3 x 5.00) after the technician''s edit');
-- owner gives technicians the job price permission
select shop_records_save('[{"kind":"settings","id":"permissions","data":{"v":{"technician":{"job_price":true},"manager":{"default_price":false}}}}]') is not null;
select login('a2','52'); select t(shop_can('job_price'),'Owner can allow technicians to edit job prices');
select login('a5','55'); select t(not shop_can('default_price') and shop_can('packages'),'Owner can limit a manager');
select t(fails($$select shop_records_save('[{"kind":"settings","id":"serviceCatalog","rev":1,"data":{"v":[{"id":"S1","name":"Oil change","type":"package","basePrice":79.99,"includedQty":5,"overagePrice":9.99},{"id":"S2","name":"Front pads","type":"service","partsPrice":99,"partsCost":30,"laborHours":1}]}}]')$$,'cannot change saved prices'),'That manager cannot change a service price');
select t(shop_records_save('[{"kind":"settings","id":"serviceCatalog","rev":1,"data":{"v":[{"id":"S1","name":"Oil change","type":"package","basePrice":84.99,"includedQty":5,"overagePrice":9.99},{"id":"S2","name":"Front pads","type":"service","partsPrice":65,"partsCost":30,"laborHours":1}]}}]')->0->>'rev'='2','...but can still change a package price');
select t(fails($$select shop_records_save('[{"kind":"settings","id":"permissions","rev":1,"data":{"v":{}}}]')$$,'owner or a manager'),'Manager cannot change permissions');
-- PIN session on the owner's login
select login('a1','51'); select t((select count(*) from price_changes where field='basePrice' and old_value='79.99' and new_value='84.99')=1,'Default price change recorded');
select t(staff_start('7','0000')->>'ok'='false' and current_shop_role()='shop_owner','Wrong PIN refused');
select staff_start('7','1234')->>'role';
select t(current_shop_role()='technician','PIN sign-in: the SERVER now sees a technician, not the owner');
select t((select count(*) from shop_records where kind='employees')=0 and jsonb_array_length(staff_list())=2 and not staff_list()::text ~ 'pin','PIN session cannot read PINs or pay; names still available');
select t(fails($$select shop_records_save('[{"kind":"settings","id":"permissions","rev":1,"data":{"v":{}}}]')$$,'owner or a manager'),'PIN session cannot change permissions');
update shops set tax_rate_pct=0;
select t((select tax_rate_pct from shops where id=u('01'))=8.25,'PIN session cannot change shop settings');
select t(shop_records_save('[{"kind":"timeclock","id":"T1","data":{"empId":7,"in":"8"}}]')->0->>'rev'='1','PIN employee can clock in');
select t(fails($$select shop_records_save('[{"kind":"timeclock","id":"T2","data":{"empId":8,"in":"8"}}]')$$,'owner or a manager'),'...but not for someone else');
select t(shop_records_save('[{"kind":"timeclock","id":"T1","rev":1,"data":{"empId":7,"in":"8","out":"5"}}]')->0->>'rev'='2','...and clock out');
select t(fails($$select shop_records_save('[{"kind":"timeclock","id":"T1","rev":2,"data":{"empId":7,"in":"6","out":"9"}}]')$$,'owner or a manager'),'...but not change finished hours');
select login('a1','59'); select t(current_shop_role()='shop_owner','The owner''s other device is not affected'); select login('a1','51');
select t(staff_end('0000')->>'ok'='false','Wrong owner PIN does not restore owner access');
do $$ begin for i in 1..4 loop perform staff_end('1111'); end loop; end $$;
select t(staff_end('4321')->>'error' ~ 'Too many','Five wrong tries lock the owner PIN for 5 minutes, even for the right one');
reset role; delete from staff_pin_tries; set role authenticated;
select staff_end('4321');
select t(current_shop_role()='shop_owner','Right owner PIN restores the owner');
select login('a3','53'); select staff_start('8','5678'); select t(current_shop_role()='cashier','A manager PIN on a cashier login stays a cashier');
-- invoices
select login('a1','51');
create temp table ids(i uuid); grant all on ids to authenticated;
insert into ids select dm_checkout_job(u('e1'),(select jsonb_agg(jsonb_build_object('label',label,'price',price)) from job_line_items where job_id=u('e1')),8.25,false);
select t((select count(*) from invoice_line_items where detail->>'qty'='3')=1 and (select total from invoice_costs)=15,'Invoice keeps quantity, unit price and cost');
select job_items_save(u('e1'),'[{"label":"Oil change","kind":"service","price":50,"detail":{"qty":1,"unit":50}}]') is not null;
insert into ids select dm_checkout_job(u('e1'),'[{"label":"Oil change","price":50}]',8.25,false);
select t((select count(distinct i) from ids)=1 and (select sum(price) from invoice_line_items)=50,'Unpaid invoice follows the changed job: same invoice, new price');
select t(fails($$select invoice_items_save((select i from ids limit 1),'[{"label":"Oil change","kind":"service","price":40,"detail":{"qty":1,"unit":30}}]')$$,'does not add up'),'Invoice edit checks the math');
select invoice_items_save((select i from ids limit 1),'[{"label":"Oil change","kind":"service","price":45,"detail":{"qty":1,"unit":50,"discount":5}}]') is null;
select t((select price from job_line_items where job_id=u('e1'))=45 and (select price from invoice_line_items)=45,'Editing the unpaid invoice updates its job too');
reset role; update invoices set status='Paid' where shop_id=u('01'); set role authenticated;
select t(fails($$select invoice_items_save((select i from ids limit 1),'[{"label":"Oil change","kind":"service","price":1}]')$$,'is paid'),'Paid invoice cannot be edited');
select t(fails($$delete from invoice_line_items$$,'is paid'),'...not even directly');
select t(fails($$select job_items_save(u('e1'),'[{"label":"Oil change","kind":"service","price":1}]')$$,'prices are locked'),'Paid job is locked');
select t(job_items_save(u('e1'),'[{"label":"Oil change","kind":"service","price":45}]') is not null,'Paid job can still be saved unchanged');
select login('b1','61'); select t((select count(*) from price_changes)=0 and (select count(*) from job_line_costs)=0 and jsonb_array_length(staff_list())=0,'Another shop sees none of it');
select t((select count(*) from line_history)=0,'...or the line history');
select login('a1','51'); select t((select count(*) from line_history where action='changed' and was->>'price'='79.99')=1,'Earlier version of a changed line is kept');
select t((select count(*) from line_history where action='removed' and was->>'label'='Pads labor')>=1 and (select count(*) from line_history where action='removed' and (was->>'cost')::numeric=15)=1,'A line taken off a job is kept in history, with its cost');
reset role; select t((select count(*) from staff_sessions where ended_at is not null)>=1,'Ended PIN sessions are closed, not deleted');
select (case when ok then 'PASS ' else 'FAIL ' end)||name from t_res order by n; select count(*) filter (where ok)||' pass, '||count(*) filter (where not ok)||' fail' from t_res;
