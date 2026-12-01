#!/bin/bash
# Notification フック: Claude が入力や許可を待っているときに macOS のデスクトップ通知を出す。
# 標準入力のフック JSON から message と cwd を取り、どのリポジトリのセッションかをタイトルに出す。
# クリックすると Ghostty を前面に出し、Herdr の中なら通知元のペインに移る。
input=$(cat)
# 判断や入力が要るとき（許可の確認・質問のダイアログ）だけ知らせる。
# 返事のあとの入力待ち（idle_prompt）とログイン完了（auth_success）は知らせない。
case "$(printf '%s' "$input" | jq -r '.notification_type // empty')" in
  idle_prompt | auth_success) exit 0 ;;
esac
message=$(printf '%s' "$input" | jq -r '.message // "入力を待っています"')
project=$(basename "$(printf '%s' "$input" | jq -r '.cwd // empty')")
title="Claude Code${project:+ — $project}"

notifier=/opt/homebrew/bin/terminal-notifier
if [ -x "$notifier" ]; then
  # クリック時のコマンド。-execute は sh で動くので、埋め込む値は形を確かめてから使う。
  on_click="/usr/bin/open -a Ghostty"
  herdr_bin=${HERDR_BIN_PATH:-/opt/homebrew/bin/herdr}
  socket=${HERDR_SOCKET_PATH:-$HOME/.config/herdr/herdr.sock}
  if [[ "$HERDR_PANE_ID" =~ ^[A-Za-z0-9:_-]+$ && -x "$herdr_bin" && "$socket" != *\'* ]]; then
    herdr="HERDR_SOCKET_PATH='$socket' '$herdr_bin'"
    on_click="$on_click; $herdr agent focus '$HERDR_PANE_ID' >/dev/null 2>&1"
    # エージェントとして登録されていないペインでは agent focus が失敗するので、ペインのあるタブに移る
    tab_id=$(HERDR_SOCKET_PATH="$socket" "$herdr_bin" pane get "$HERDR_PANE_ID" 2>/dev/null | jq -r '.result.pane.tab_id // empty')
    if [[ "$tab_id" =~ ^[A-Za-z0-9:_-]+$ ]]; then
      on_click="$on_click || $herdr tab focus '$tab_id' >/dev/null 2>&1"
    fi
  fi
  # -group で同じペインの古い通知を置き換える
  "$notifier" -title "$title" -message "$message" -sound Glass \
    -group "claude-${HERDR_PANE_ID:-$project}" \
    -execute "$on_click" >/dev/null 2>&1
  exit 0
fi

# terminal-notifier が無いときの予備（クリックするとスクリプトエディタが開く）
# 文字列は argv で渡し、AppleScript に埋め込まない（引用符でスクリプトが壊れないように）
osascript - "$title" "$message" <<'APPLESCRIPT' >/dev/null 2>&1
on run argv
  display notification (item 2 of argv) with title (item 1 of argv) sound name "Glass"
end run
APPLESCRIPT
exit 0
