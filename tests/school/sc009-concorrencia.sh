#!/usr/bin/env bash
# PKG-2 / SC-009 — concurrency proof on a disposable PostgreSQL (001–055 replayed).
# Real, separate psql sessions (separate backends and transactions) call the official
# RPC public.matricular_estudante as role authenticated with the gestor's JWT sub.
#   R1  last seat, staggered: session 1 holds its transaction open; session 2 is shown
#       BLOCKED on the class row lock (pg_stat_activity) and is refused after commit.
#   R2  last seat, simultaneous start, 10 rounds: exactly one winner per round.
#   R3  same student, two classes of the same course/year at once: exactly one wins.
#   R4  REPEATABLE READ on a capped class is refused (fail closed).
# Fixtures are committed (both sessions must see them) and always removed at exit.
# Uses the libpq environment of the caller (PGHOST/PGPORT/PGUSER/PGDATABASE...), or the
# connection URI in SC009_DB_URL when set (ephemeral staging stack).
set -uo pipefail
PSQL=(psql ${SC009_DB_URL:+"$SC009_DB_URL"} -X -q -v ON_ERROR_STOP=1 -At)
OUT=$(mktemp -d)
FAIL=0
T=ab900000-0000-0000-0000-000000000001        # tenant
G_AUTH=ab930000-0000-0000-0000-000000000001     # gestor auth uid
ROUNDS=10

pass() { echo "SC009_RACE $1: PASS ($2)"; }
fail() { echo "SC009_RACE $1: FAIL ($2)"; FAIL=1; }

cleanup() {
  "${PSQL[@]}" >/dev/null 2>&1 <<SQL
delete from public.tenants where id = '$T';
delete from auth.users where email like '%@sc009race.invalid';
SQL
  rm -rf "$OUT"
}
trap cleanup EXIT

setup() {
  "${PSQL[@]}" <<SQL
insert into auth.users(id, email, email_confirmed_at) values ('$G_AUTH','sc009-race-gestor@sc009race.invalid',now());
insert into public.tenants(id, nome, slug, ativo) values ('$T','SC009 RACE','sc009-race',true);
insert into public.unidades(id, tenant_id, nome, ativo) values ('ab920000-0000-0000-0000-000000000001','$T','Sede',true);
insert into public.usuarios(id, auth_user_id, tenant_id, unidade_id, perfil, nome, email, ativo) values
 ('ab940000-0000-0000-0000-000000000001','$G_AUTH','$T','ab920000-0000-0000-0000-000000000001','gestor','Race Gestor','sc009-race-gestor@sc009race.invalid',true),
 ('ab940000-0000-0000-0000-000000000011',null,'$T','ab920000-0000-0000-0000-000000000001','aluno','Race Aluno 1','a1@sc009race.invalid',true),
 ('ab940000-0000-0000-0000-000000000012',null,'$T','ab920000-0000-0000-0000-000000000001','aluno','Race Aluno 2','a2@sc009race.invalid',true),
 ('ab940000-0000-0000-0000-000000000013',null,'$T','ab920000-0000-0000-0000-000000000001','aluno','Race Aluno 3','a3@sc009race.invalid',true);
insert into public.anos_letivos(id, tenant_id, nome, data_inicio, data_fim, regime)
values ('ab960000-0000-0000-0000-000000000001','$T','Race 2027','2027-02-01','2027-12-15','bimestral');
-- one course + one class with ONE seat per round (R1 uses round 0); R3 uses two open classes.
insert into public.cursos(id, tenant_id, nome, ativo)
select ('ab950000-0000-0000-0000-' || lpad(i::text, 12, '0'))::uuid, '$T', 'Race curso ' || i, true from generate_series(0, $ROUNDS + 1) i;
insert into public.turmas(id, tenant_id, curso_id, unidade_id, ano_letivo_id, nome, max_alunos, ativa)
select ('ab970000-0000-0000-0000-' || lpad(i::text, 12, '0'))::uuid, '$T', ('ab950000-0000-0000-0000-' || lpad(i::text, 12, '0'))::uuid,
       'ab920000-0000-0000-0000-000000000001', 'ab960000-0000-0000-0000-000000000001', 'Race turma ' || i, 1, true
from generate_series(0, $ROUNDS) i;
insert into public.turmas(id, tenant_id, curso_id, unidade_id, ano_letivo_id, nome, max_alunos, ativa) values
 ('ab970000-0000-0000-0000-000000000901','$T','ab950000-0000-0000-0000-$(printf '%012d' $((ROUNDS + 1)))','ab920000-0000-0000-0000-000000000001','ab960000-0000-0000-0000-000000000001','Race dup A',null,true),
 ('ab970000-0000-0000-0000-000000000902','$T','ab950000-0000-0000-0000-$(printf '%012d' $((ROUNDS + 1)))','ab920000-0000-0000-0000-000000000001','ab960000-0000-0000-0000-000000000001','Race dup B',null,true);
SQL
}

# enroll <label> <aluno> <turma> <hold_seconds> [isolation]
enroll() {
  local label=$1 aluno=$2 turma=$3 hold=$4 iso=${5:-}
  PGAPPNAME="sc009-race-$label" "${PSQL[@]}" > "$OUT/$label.out" 2>&1 <<SQL
begin ${iso:+isolation level $iso};
select set_config('request.jwt.claim.sub', '$G_AUTH', true) is not null;
select set_config('request.jwt.claims', '{"sub":"$G_AUTH","role":"authenticated"}', true) is not null;
set local role authenticated;
select 'MATRICULA=' || public.matricular_estudante('$aluno'::uuid, '$turma'::uuid);
select pg_sleep($hold);
commit;
SQL
  echo $? > "$OUT/$label.rc"
}
ok_of()  { grep -q '^MATRICULA=' "$OUT/$1.out"; }
err_of() { grep -o 'ERROR: .*' "$OUT/$1.out" | head -1; }
ativas() { "${PSQL[@]}" -c "select count(*) from public.matriculas where turma_id = '$1' and situacao = 'ativa'"; }

setup || { echo "SC009_RACE SETUP: FAIL"; exit 1; }
A1=ab940000-0000-0000-0000-000000000011; A2=ab940000-0000-0000-0000-000000000012; A3=ab940000-0000-0000-0000-000000000013
turma_n() { echo "ab970000-0000-0000-0000-$(printf '%012d' "$1")"; }

# ---- R1: staggered, with proof that session 2 waited on the class row lock.
T0=$(turma_n 0)
enroll r1-s1 "$A1" "$T0" 2 & P1=$!
sleep 0.5
enroll r1-s2 "$A2" "$T0" 0 & P2=$!
BLOCKED=""
for _ in $(seq 1 30); do
  BLOCKED=$("${PSQL[@]}" -c "select wait_event_type || ':' || wait_event from pg_stat_activity where application_name = 'sc009-race-r1-s2' and wait_event_type = 'Lock'")
  [[ -n "$BLOCKED" ]] && break
  sleep 0.05
done
wait $P1 $P2
if [[ -n "$BLOCKED" ]]; then pass R1-SESSAO-2-AGUARDA-TRAVA "pg_stat_activity: $BLOCKED"; else fail R1-SESSAO-2-AGUARDA-TRAVA "session 2 was never seen waiting on a lock"; fi
if ok_of r1-s1 && ! ok_of r1-s2 && [[ "$(err_of r1-s2)" == "ERROR:  turma sem vagas disponiveis" ]] && [[ "$(ativas "$T0")" == 1 ]]; then
  pass R1-ULTIMA-VAGA-ESCALONADA "s1 matriculou; s2: $(err_of r1-s2); ativas=1"
else
  fail R1-ULTIMA-VAGA-ESCALONADA "s1=$(cat "$OUT/r1-s1.out" | tr '\n' ' ') s2=$(cat "$OUT/r1-s2.out" | tr '\n' ' ') ativas=$(ativas "$T0")"
fi

# ---- R2: simultaneous start, ROUNDS rounds, one seat each.
WINS=0; BAD=0
for i in $(seq 1 "$ROUNDS"); do
  Ti=$(turma_n "$i")
  enroll "r2-$i-a" "$A1" "$Ti" 0.2 & Pa=$!
  enroll "r2-$i-b" "$A2" "$Ti" 0.2 & Pb=$!
  wait $Pa $Pb
  n_ok=0; for s in a b; do ok_of "r2-$i-$s" && n_ok=$((n_ok + 1)); done
  loser_ok=1
  for s in a b; do
    if ! ok_of "r2-$i-$s" && [[ "$(err_of "r2-$i-$s")" != "ERROR:  turma sem vagas disponiveis" ]]; then loser_ok=0; fi
  done
  if [[ $n_ok == 1 && $loser_ok == 1 && "$(ativas "$Ti")" == 1 ]]; then WINS=$((WINS + 1)); else BAD=$((BAD + 1)); fi
done
if [[ $BAD == 0 ]]; then pass R2-ULTIMA-VAGA-SIMULTANEA "$WINS/$ROUNDS rodadas com exatamente 1 vencedor e 1 recusa 'turma sem vagas disponiveis'"; else fail R2-ULTIMA-VAGA-SIMULTANEA "$BAD/$ROUNDS rodadas inconsistentes"; fi

# ---- R3: same student, two classes of the same course and year, at the same time.
enroll r3-a "$A3" ab970000-0000-0000-0000-000000000901 0.3 & Pa=$!
enroll r3-b "$A3" ab970000-0000-0000-0000-000000000902 0.3 & Pb=$!
wait $Pa $Pb
n_ok=0; for s in a b; do ok_of "r3-$s" && n_ok=$((n_ok + 1)); done
LOSER=$( (ok_of r3-a && err_of r3-b) || err_of r3-a )
DUP=$("${PSQL[@]}" -c "select count(*) from public.matriculas where usuario_id = '$A3' and situacao = 'ativa'")
if [[ $n_ok == 1 && "$LOSER" == "ERROR:  estudante ja possui matricula ativa neste curso e ano letivo" && "$DUP" == 1 ]]; then
  pass R3-DUPLICIDADE-SIMULTANEA "1 matrícula ativa; recusa: $LOSER"
else
  fail R3-DUPLICIDADE-SIMULTANEA "ok=$n_ok loser=$LOSER ativas=$DUP"
fi

# ---- R4: REPEATABLE READ on a capped class is refused (stale snapshot would overbook).
"${PSQL[@]}" -c "delete from public.matriculas where turma_id = '$(turma_n 1)'" >/dev/null
enroll r4 "$A3" "$(turma_n 1)" 0 "repeatable read"
if ! ok_of r4 && [[ "$(err_of r4)" == "ERROR:  matricula em turma com vagas exige isolamento read committed ou serializable" ]]; then
  pass R4-REPEATABLE-READ-FAIL-CLOSED "$(err_of r4)"
else
  fail R4-REPEATABLE-READ-FAIL-CLOSED "$(cat "$OUT/r4.out" | tr '\n' ' ')"
fi

if [[ $FAIL == 0 ]]; then echo "SC009_RACE: PASS (R1-R4)"; else echo "SC009_RACE: FAIL"; fi
exit $FAIL
