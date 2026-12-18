-- Catálogo de FKs do schema public, para scripts/check-postgrest-embeds.mjs.
-- Uso (banco descartável já migrado): psql -At -F'|' -f tests/school/sql/postgrest_fk_catalog.sql
-- Saída: tabela_filha|tabela_pai|nome_da_constraint  (uma FK por linha, ordenada)
select c.conrelid::regclass::text, c.confrelid::regclass::text, c.conname
from pg_catalog.pg_constraint c
where c.contype = 'f'
  and c.connamespace = 'public'::regnamespace
  and c.confrelid::regclass::text not like '%.%'
order by 1, 2, 3;
