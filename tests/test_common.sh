#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck disable=SC2034 # lib.sh reads CODE
# call 'code': run code with common.sh loaded.
call() { : > "$CALLS"; CODE=0; OUT=$("$BASH_BIN" -c "source '$ROOT/common.sh'; $1" 2>&1 </dev/null) || CODE=$?; }

for name in a my-api a1 "a$(printf '%048d' 0)"; do call "valid_service_name '$name'"; check "accepts service name $name" ok; done
for name in "" A 1a a- my_api "a b" "a$(printf '%049d' 0)"; do call "valid_service_name '$name'"; check "rejects service name '$name'" fails; done

call "valid_resources 512Mi 1 80 gen2 0 10"; check "default resources" ok
call "valid_resources '' '' '' '' '' ''"; check "no resources given" ok
call "valid_resources 256Mi 1 80 gen2 '' ''"; check "gen2 needs 512Mi" fails
call "valid_resources 8Gi 1 '' '' '' ''"; check "1 CPU with 8Gi" fails
call "valid_resources 1Gi 4 '' '' '' ''"; check "4 CPU with 1Gi" fails
call "valid_resources '' 0.5 80 '' '' ''"; check "half a CPU with concurrency 80" fails
call "valid_resources '' '' '' '' 5 2"; check "min above max" fails
call "valid_resources '' '' '' '' 08 9"; check "leading zero is decimal" ok
call "valid_port 70000"; check "port out of range" fails

call "join_list A=1 B=2"; check "plain list" test "$OUT" = "A=1,B=2"
call "join_list A=1,2 B=x"; check "comma in a value" test "$OUT" = "^@@^A=1,2@@B=x"
call "join_list A=1,2 B=me@@x"; check "comma and @@ in values" test "$OUT" = "^##^A=1,2##B=me@@x"

cat > .env <<'ENV'
# comment
export A=1
B="two words"
C='x#y=z'

PORT=3000
D=
ENV
call "ENV_VARS=(); read_env_file .env; printf '%s|' \"\${ENV_VARS[@]}\""
check "env file values" says "A=1|B=two words|C=x#y=z|D=|"
check "env file skips PORT" says "Skipped PORT"

call "format_cmd gcloud --update-env-vars=KEY=hunter2 --build-arg=T=hunter2 'a b'"
check "displayed commands hide values" silent_on hunter2

call "echo new | write_file fresh; echo changed | write_file fresh; cat fresh"
check "existing file is kept without consent" says "Kept your existing fresh"
call "ASSUME_YES=true; echo changed | write_file fresh"
check "replaced file" file_has fresh changed
check "backup of replaced file" file_has fresh.bak new

# The wrapper functions must not hide that a tool is missing.
OUT=$(PATH=/nonexistent "$(type -P "$BASH_BIN")" -c "TOOLKIT_DIR=x; $(sed -n '/^has_cmd/p;/^gcloud()/p' "$ROOT/common.sh"); has_cmd gcloud && echo found || echo missing")
check "missing tool is noticed" test "$OUT" = missing

call "ask X 'Needed value'"; check "required value without input stops" fails
call "confirm_danger 'Delete?'"; check "end of input never confirms a deletion" fails
call "NON_INTERACTIVE=true; confirm_danger 'Delete?'"; check "non-interactive never confirms a deletion" fails
finish
