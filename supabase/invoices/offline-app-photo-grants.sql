-- Preserve the exact legacy LINE numeric ID checks. The only additional source
-- is a content-addressed app ID, tied to the already authorized image hash.
alter table invoice_worker.photo_read_grants
 add constraint photo_read_grants_source_message_id_check
 check (
   message_id ~ '^[0-9]{1,40}$'
   or (message_id ~ '^app-[0-9a-f]{64}$' and message_id = 'app-' || image_sha256)
 ) not valid;
alter table invoice_worker.photo_read_grants validate constraint photo_read_grants_source_message_id_check;
alter table invoice_worker.photo_read_grants drop constraint photo_read_grants_message_id_check;
