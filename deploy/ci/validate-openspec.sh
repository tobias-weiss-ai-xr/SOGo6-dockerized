#!/usr/bin/env bash
# OpenSpec layout + content validation, driven by deploy/ci/openspec-roots.txt.
#
# Why a table: the three roots in this repo are in three different states
# (live CLI root, frozen legacy root, deliberately archived) and the previous
# workflow hard-coded one shape for all of them, so it has been red since the
# server and UI retired their .openspec/ trees. A row per root makes the
# expected state explicit and reviewed; adding a root is a one-line change.
#
# What it checks, per row
#   cli       marker files exist; `openspec validate --all` exits 0
#   legacy    marker files exist (structure only, the CLI does not read it)
#   archived  archive/openspec/ exists AND no .openspec/ crept back
#
# Then, across all roots: markdownlint and codespell on spec markdown, with
# the project's relaxed rule set. Both are advisory by default so a stray
# long line cannot mask a real validation failure; OPENSPEC_LINT_STRICT=1
# turns them into hard failures.
#
# Switches
#   OPENSPEC_BIN          openspec binary to use (default: pinned install below)
#   OPENSPEC_STRICT=1     run `openspec validate --strict` (RFC 2119 wording,
#                         requirement length); advisory style rules become errors
#   OPENSPEC_LINT_STRICT=1 make markdownlint/codespell findings fatal
#   OPENSPEC_SKIP_LINT=1  skip markdownlint/codespell entirely
#
# Exit codes: 0 pass, 1 validation failure, 2 usage/table error.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TABLE="${OPENSPEC_TABLE:-$ROOT_DIR/deploy/ci/openspec-roots.txt}"
OPENSPEC_VERSION="${OPENSPEC_VERSION:-2.2.0}"
STRICT="${OPENSPEC_STRICT:-0}"
LINT_STRICT="${OPENSPEC_LINT_STRICT:-0}"
SKIP_LINT="${OPENSPEC_SKIP_LINT:-0}"

cd "$ROOT_DIR"
failures=0
warn_count=0
ok()   { printf '  \033[32m✅\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m❌\033[0m %s\n' "$*"; failures=$((failures + 1)); }
warn() { printf '  \033[33m⚠️\033[0m %s\n' "$*"; warn_count=$((warn_count + 1)); }

[ -f "$TABLE" ] || { echo "::error::table not found: $TABLE"; exit 2; }

# --- openspec binary: use $OPENSPEC_BIN, else a pinned install in a temp dir ---
resolve_openspec() {
  if [ -n "${OPENSPEC_BIN:-}" ]; then
    if command -v "$OPENSPEC_BIN" >/dev/null 2>&1; then echo "$OPENSPEC_BIN"; else echo "::error::OPENSPEC_BIN not executable: $OPENSPEC_BIN" >&2; fi
    return
  fi
  local dir="${RUNNER_TEMP:-$(mktemp -d)}/openspec-cli"
  if [ ! -x "$dir/node_modules/.bin/openspec" ]; then
    # stderr: stdout of this function IS the binary path (captured by the caller)
    echo "  installing @fission-ai/openspec@$OPENSPEC_VERSION into $dir" >&2
    mkdir -p "$dir"
    if [ ! -f "$dir/package.json" ]; then ( cd "$dir" && npm init -y >/dev/null ); fi
    ( cd "$dir" && npm install --no-audit --no-fund --silent "@fission-ai/openspec@$OPENSPEC_VERSION" )
  fi
  echo "$dir/node_modules/.bin/openspec"
}

# Rows are whitespace-separated with optional leading '# ' comments; normalise
# to tabs once so every loop reads the same way.
read_table() { tr -s ' \t' '\t' < "$TABLE"; }

need_cli=0
while IFS=$'\t' read -r _path _layout _req; do
  case "$_path" in ''|'#'*) continue;; esac
  [ "$_layout" = "cli" ] && need_cli=1
done < <(read_table)
OPENSPEC=""
OPENSPEC=""
if [ "$need_cli" = 1 ]; then OPENSPEC="$(resolve_openspec | tail -n1)" || true; fi

echo "📁 OpenSpec roots (from ${TABLE#"$ROOT_DIR"/}):"
cli_roots=()
while IFS=$'\t' read -r path layout required; do
  case "$path" in ''|'#'*) continue;; esac
  [ -n "$layout" ] || { echo "::error::malformed table row: '$path $layout $required'"; exit 2; }
  case "$layout" in cli|legacy|archived) ;; *) echo "::error::unknown layout '$layout' for $path"; exit 2;; esac
  label="$path ($layout)"
  case "$layout" in
    cli)
      if [ -f "$path/openspec/config.yaml" ]; then ok "$label: openspec/config.yaml"; else bad "$label: openspec/config.yaml missing"; fi
      if [ -d "$path/openspec/changes" ]; then ok "$label: openspec/changes/"; else bad "$label: openspec/changes/ missing"; fi
      cli_roots+=("$path")
      ;;
    legacy)
      if [ -f "$path/.openspec/project.spec.md" ]; then ok "$label: .openspec/project.spec.md"; else bad "$label: .openspec/project.spec.md missing"; fi
      if [ -d "$path/.openspec/specs" ]; then ok "$label: .openspec/specs/ ($(find "$path/.openspec/specs" -name '*.spec.md' | wc -l) specs)"; else bad "$label: .openspec/specs/ missing"; fi
      ;;
    archived)
      if [ -d "$path/archive/openspec" ]; then ok "$label: archive/openspec/ ($(find "$path/archive/openspec" -name '*.spec.md' | wc -l) specs)"; else bad "$label: archive/openspec/ missing"; fi
      if [ -e "$path/.openspec" ]; then bad "$label: .openspec/ is retired here but present again"; else ok "$label: no stray .openspec/"; fi
      ;;
  esac
done < <(read_table)

# --- content: the real validator, on every live CLI root ---
if [ "$need_cli" = 1 ] && [ ! -x "$OPENSPEC" ]; then
  echo "::error::openspec binary not executable or not found; set OPENSPEC_BIN"; exit 2
fi
echo "📝 openspec validate (strict=$STRICT):"
strict_flag=()
[ "$STRICT" = "1" ] && strict_flag=(--strict)
for path in "${cli_roots[@]:-}"; do
  [ -n "$path" ] || continue
  dir="$path"; [ "$dir" = "." ] && dir="$ROOT_DIR"
  if out="$(cd "$dir" && "$OPENSPEC" validate --all "${strict_flag[@]}" 2>&1)"; then
    ok "$path: $(printf '%s\n' "$out" | grep -E '^Totals:' || echo 'validate passed')"
  else
    bad "$path: openspec validate failed"
    printf '%s\n' "$out" | grep -E '✖|✗|ERROR|Error|Details|Totals' | head -20 | sed 's/^/      /'
  fi
  # Warnings never fail the gate, but show them so they are not invisible.
  printf '%s\n' "$out" | grep -E '⚠|\[WARNING\]|\[INFO\]' | head -5 | sed 's/^/      /' || true
done

# --- lint & spelling (advisory unless OPENSPEC_LINT_STRICT=1) ---
# Frozen trees (legacy/archived) carry thousands of cosmetic findings; they are
# counted and sampled, never dumped. A findings file is kept for the job log.
if [ "$SKIP_LINT" != "1" ]; then
  echo "📝 markdownlint + codespell:"
  md_dirs=()
  while IFS=$'\t' read -r path layout _; do
    case "$path" in ''|'#'*) continue;; esac
    case "$layout" in
      cli)      md_dirs+=("$path/openspec");;
      legacy)   md_dirs+=("$path/.openspec");;
      archived) md_dirs+=("$path/archive/openspec");;
    esac
  done < <(read_table)
  mapfile -t files < <(find "${md_dirs[@]}" -name '*.md' -type f 2>/dev/null | sort)
  findings_file="${RUNNER_TEMP:-/tmp}/openspec-lint-findings.txt"
  : > "$findings_file"
  if [ "${#files[@]}" -eq 0 ]; then
    warn "no markdown files found to lint"
  else
    if command -v markdownlint >/dev/null 2>&1; then
      # `|| true`: the exit code is evaluated from the findings count below, so a
      # non-zero lint exit cannot abort the script under set -e/pipefail.
      markdownlint "${files[@]}" --disable MD013 MD033 MD041 >> "$findings_file" 2>&1 || true
      n=$(grep -c ' MD[0-9]' "$findings_file" || true)
      if [ "$n" -eq 0 ]; then
        ok "markdownlint: clean (${#files[@]} files)"
      elif [ "$LINT_STRICT" = "1" ]; then
        bad "markdownlint: $n findings (strict) — see $findings_file"
      else
        warn "markdownlint: $n findings (advisory; top: $(grep -o ' MD[0-9]*' "$findings_file" | sort | uniq -c | sort -rn | head -3 | awk '{printf "%s×%s ", $2, $1}'))"
      fi
      sed -n '1,10p' "$findings_file" | sed 's/^/      /'
    else
      warn "markdownlint not installed — skipped"
    fi
    if command -v codespell >/dev/null 2>&1; then
      codespell "${md_dirs[@]}" > "$findings_file.cs" 2>&1 || true
      n=$(grep -c '^[^ ].*:[0-9]' "$findings_file.cs" || true)
      if [ "$n" -eq 0 ]; then
        ok "codespell: clean"
      elif [ "$LINT_STRICT" = "1" ]; then
        bad "codespell: $n findings (strict) — see $findings_file.cs"
      else
        warn "codespell: $n findings (advisory)"
      fi
      sed -n '1,10p' "$findings_file.cs" | sed 's/^/      /'
    else
      warn "codespell not installed — skipped"
    fi
  fi
fi

echo
echo "📊 Total: $failures failure(s), $warn_count warning(s)"
spec_total=$(find . -path '*/node_modules' -prune -o -name '*.spec.md' -not -path '*/node_modules/*' -print 2>/dev/null | wc -l)
echo "   *.spec.md across all roots: $spec_total"
if [ "$failures" -gt 0 ]; then
  echo "❌ OpenSpec validation FAILED"
  exit 1
fi
echo "✅ OpenSpec validation PASSED"
