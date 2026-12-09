#!/bin/bash
# exclusions.sh - 指定のディレクトリを Time Machine・Spotlight・Raycast から外す
#
# 何度実行しても安全。無いディレクトリは作らずに飛ばす。
# Spotlight は .metadata_never_index が効かないため、手動手順を案内する。
# Raycast は ~/.rayignore に区画を書いて管理する (Raycast v2 以降で有効)。
# macOS 標準の bash 3.2 で動くように書いている。
#
# Usage: ./exclusions.sh [--dry-run] [--check]
#   -n, --dry-run   何も変えずに、何をするかだけを表示する
#   --check         何も変えずに、今の状態だけを表示する
#   -h, --help      この説明を表示する
set -euo pipefail

DRY_RUN=0
CHECK=0
while [ $# -gt 0 ]; do
  case "$1" in
    -n|--dry-run) DRY_RUN=1 ;;
    --check) CHECK=1 ;;
    -h|--help) sed -n '2,/^set -euo pipefail/{/^set /d;s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
    *) printf 'unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
  shift
done

[ "$(uname -s)" = Darwin ] || { echo "macOS 用" >&2; exit 1; }

# ------------------------------------
# 対象ディレクトリ ($HOME からの相対パス、1 行 1 つ)
# ------------------------------------
target_dirs() {
  cat <<'EOF'
Library/Caches
Library/pnpm
Library/Application Support/Claude
Library/Application Support/Codex
Library/Application Support/Cursor
Library/Application Support/Antigravity
.claude
.codex
.cursor
.gemini
.grok
EOF
}

# Spotlight の検索のプライバシーに足す対象かどうかを返す。
# ホーム直下のドットで始まるディレクトリと Library/Caches はもともと対象外。
is_spotlight_target() {
  case "$1" in
    Library/Caches) return 1 ;;
    Library/*) return 0 ;;
    *) return 1 ;;
  esac
}

# ------------------------------------
# helpers
# ------------------------------------
log()  { printf '\033[1;34m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '    [dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

# 大文字・小文字が一覧と異なる実ディレクトリがあればその相対パスを返す
actual_rel_path() {
  local rel="$1"
  local parent_rel base_name parent_dir lower_base entry name lower_name
  parent_rel="$(dirname "$rel")"
  base_name="$(basename "$rel")"
  if [ "$parent_rel" = "." ]; then
    parent_dir="$HOME"
  else
    parent_dir="$HOME/$parent_rel"
  fi
  [ -d "$parent_dir" ] || return 0
  lower_base="$(printf '%s' "$base_name" | tr '[:upper:]' '[:lower:]')"
  for entry in "$parent_dir"/* "$parent_dir"/.[!.]*; do
    [ -e "$entry" ] || continue
    name="$(basename "$entry")"
    lower_name="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')"
    if [ "$lower_name" = "$lower_base" ] && [ "$name" != "$base_name" ]; then
      if [ "$parent_rel" = "." ]; then
        printf '%s\n' "$name"
      else
        printf '%s/%s\n' "$parent_rel" "$name"
      fi
      return 0
    fi
  done
}

# ------------------------------------
# --check
# ------------------------------------
do_check() {
  local rayignore="$HOME/.rayignore"
  local rel path exist tm_status md_count marker ray_status actual
  log "除外設定の状態"
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    path="$HOME/$rel"
    if [ -d "$path" ]; then
      exist="あり"
      tm_status="$(tmutil isexcluded "$path" 2>/dev/null | sed 's/^\(\[[^]]*\]\).*/\1/' || true)"
      [ -n "$tm_status" ] || tm_status="不明"
      md_count="$(mdfind -count -onlyin "$path" 'kMDItemContentTypeTree == "public.item"' 2>/dev/null || echo "不明")"
      if [ -e "$path/.metadata_never_index" ]; then
        marker="あり"
      else
        marker="なし"
      fi
    else
      exist="なし"
      tm_status="-"
      md_count="-"
      marker="-"
    fi

    ray_status="なし"
    if [ -f "$rayignore" ]; then
      if grep -q -F -x "/$rel/" "$rayignore" 2>/dev/null; then
        ray_status="あり"
      else
        actual="$(actual_rel_path "$rel")"
        if [ -n "$actual" ] && grep -q -F -x "/$actual/" "$rayignore" 2>/dev/null; then
          ray_status="あり"
        fi
      fi
    fi

    printf '    ~/%-34s 存在:%-4s TM:%-11s Spotlight:%-6s 目印:%-4s rayignore:%s\n' \
      "$rel" "$exist" "$tm_status" "$md_count" "$marker" "$ray_status"
  done <<EOF
$(target_dirs)
EOF
}

# ------------------------------------
# Time Machine
# ------------------------------------
FAILED=0

apply_exclusions() {
  local rel path tm_out
  log "Time Machine の除外設定"
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    path="$HOME/$rel"
    if [ ! -d "$path" ]; then
      info "無いので飛ばす（できたあとに ./setup.sh --only exclude をもう一度）: ~/$rel"
      continue
    fi
    tm_out="$(tmutil isexcluded "$path" 2>/dev/null || true)"
    case "$tm_out" in
      "[Excluded]"*)
        info "Time Machine: 外れている (~/$rel)"
        ;;
      *)
        if ! run tmutil addexclusion "$path"; then
          warn "tmutil addexclusion に失敗した: ~/$rel"
          FAILED=1
        fi
        ;;
    esac
  done <<EOF
$(target_dirs)
EOF
}

# ------------------------------------
# Raycast (.rayignore)
# ------------------------------------
RAY_START="# >>> dotfiles exclusions (exclusions.sh が書く。この区画は手で編集しない) >>>"
RAY_END="# <<< dotfiles exclusions <<<"

build_rayignore_section() {
  local rel actual
  printf '%s\n' "$RAY_START"
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    printf '/%s/\n' "$rel"
    actual="$(actual_rel_path "$rel")"
    if [ -n "$actual" ]; then
      printf '/%s/\n' "$actual"
    fi
  done <<EOF
$(target_dirs)
EOF
  printf '%s\n' "$RAY_END"
}

update_rayignore() {
  local rayignore="$HOME/.rayignore"
  log "Raycast (~/.rayignore)"

  if [ -L "$rayignore" ]; then
    warn "$rayignore はシンボリックリンクのため書き換えない"
    return 0
  fi

  local section outside new_content tmp
  section="$(build_rayignore_section)"

  if [ -f "$rayignore" ]; then
    # 既存の区画を除いた行を保ち、末尾の空行を整えて新しい区画を足す
    outside="$(awk -v start="$RAY_START" -v end="$RAY_END" '
      $0 == start { skip = 1; next }
      $0 == end { skip = 0; next }
      !skip { print }
    ' "$rayignore")"
    if [ -n "$outside" ]; then
      new_content="$outside"$'\n\n'"$section"
    else
      new_content="$section"
    fi
  else
    new_content="$section"
  fi

  if [ -f "$rayignore" ] && printf '%s\n' "$new_content" | cmp -s - "$rayignore"; then
    info "変更なし: ~/.rayignore"
    return 0
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    info "[dry-run] ~/.rayignore を更新する"
    return 0
  fi

  tmp="$(mktemp "$HOME/.rayignore.XXXXXX")"
  if ! printf '%s\n' "$new_content" > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  mv "$tmp" "$rayignore"
  info "更新した: ~/.rayignore"
}

# ------------------------------------
# 手で行うことの表示
# ------------------------------------
print_manual_steps() {
  local rel rc_ver rc_major
  log "手で行うこと"
  info "Spotlight (.metadata_never_index は効かないため、手動で設定する):"
  info "  システム設定 → Spotlight → 検索のプライバシー に、次のフォルダーを足す:"
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    if is_spotlight_target "$rel"; then
      info "    ~/$rel"
    fi
  done <<EOF
$(target_dirs)
EOF

  if rc_ver="$(defaults read /Applications/Raycast.app/Contents/Info CFBundleShortVersionString 2>/dev/null)"; then
    rc_major="${rc_ver%%.*}"
    case "$rc_major" in
      ''|*[!0-9]*) ;;
      *)
        if [ "$rc_major" -lt 2 ]; then
          info "Raycast (現在 v$rc_ver): .rayignore は Raycast v2 以降で有効。"
          info "  v1 のあいだは Spotlight の検索のプライバシーに足すことでファイル検索から外れる。"
        fi
        ;;
    esac
  fi
}

# ------------------------------------
# main
# ------------------------------------
if [ "$CHECK" -eq 1 ]; then
  do_check
  exit 0
fi

apply_exclusions
update_rayignore
print_manual_steps

if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
