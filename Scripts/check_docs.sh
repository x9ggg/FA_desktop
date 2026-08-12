#!/bin/bash
# 文档约束机械检查（链接 / B 组术语 / 禁用词 / README 行数）
# 纯 shell、零第三方依赖；可独立执行，失败时给出文件与行号。
# 兼容 macOS /bin/bash 3.2（变量紧邻非 ASCII 时必须用 ${var}）。
set -euo pipefail
cd "$(dirname "$0")/.."

README="README.md"
GUIDE="docs/GUIDE.md"
GLOSSARY="docs/GLOSSARY.md"
CONTEXT="CONTEXT.md"
README_MAX_LINES=120

failures=0

fail() {
  printf '错误 [%s] %s\n' "$1" "$2" >&2
  failures=$((failures + 1))
}

info() {
  printf '%s\n' "$1"
}

trim() {
  # shellcheck disable=SC2001
  printf '%s' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

# ---------------------------------------------------------------------------
# ① 链接：三份用户文档中的 Markdown 相对路径必须存在
# ---------------------------------------------------------------------------
check_links() {
  info "① 检查相对链接..."
  local file line_no line rest raw target dir path resolved

  for file in "$README" "$GUIDE" "$GLOSSARY"; do
    if [ ! -f "$file" ]; then
      fail "${file}:0" "用户文档不存在，无法检查链接"
      continue
    fi
    dir=$(dirname "$file")
    line_no=0
    while IFS= read -r line || [ -n "$line" ]; do
      line_no=$((line_no + 1))
      rest=$line
      while :; do
        case "$rest" in
          *']('*')'*) ;;
          *) break ;;
        esac
        raw=${rest#*']('}
        raw=${raw%%')'*}
        rest=${rest#*']('"${raw}"')'}

        # 去掉可选 title
        target=$(printf '%s' "$raw" | sed 's/[[:space:]]*"[^"]*"[[:space:]]*$//;s/[[:space:]]*'\''[^'\'']*'\''[[:space:]]*$//')
        target=$(trim "$target")

        case "$target" in
          ''|\#*) continue ;;
          http://*|https://*|mailto:*|ftp://*) continue ;;
        esac

        path=$target
        case "$path" in
          *'#'*) path=${path%%'#'*} ;;
        esac
        if [ -z "$path" ]; then
          continue
        fi

        case "$path" in
          /*) resolved=$path ;;
          *) resolved="${dir}/${path}" ;;
        esac

        case "$path" in
          */)
            if [ ! -d "${resolved%/}" ]; then
              fail "${file}:${line_no}" "死链（目录不存在）: ${target} -> ${resolved}"
            fi
            ;;
          *)
            if [ ! -e "$resolved" ]; then
              fail "${file}:${line_no}" "死链（路径不存在）: ${target} -> ${resolved}"
            fi
            ;;
        esac
      done
    done < "$file"
  done
}

# ---------------------------------------------------------------------------
# ② 术语：GLOSSARY B 组 ### 标题须在 Sources/**/*.swift 中字面出现
# ---------------------------------------------------------------------------
check_glossary_b_titles() {
  info "② 检查术语表 B 组标题是否出现在界面源码..."
  if [ ! -f "$GLOSSARY" ]; then
    fail "${GLOSSARY}:0" "术语表不存在"
    return 0
  fi
  if [ ! -d Sources ]; then
    fail "Sources:0" "Sources 目录不存在，无法校验界面字面量"
    return 0
  fi

  local line_no=0 in_b=0 line title
  while IFS= read -r line || [ -n "$line" ]; do
    line_no=$((line_no + 1))
    case "$line" in
      '## B 组'*|'## B组'*)
        in_b=1
        continue
        ;;
    esac
    if [ "$in_b" -eq 1 ]; then
      case "$line" in
        '## '*)
          in_b=0
          continue
          ;;
        '### '*)
          title=${line#\#\#\# }
          title=$(trim "$title")
          if [ -z "$title" ]; then
            continue
          fi
          if ! grep -R -F -n --include='*.swift' -e "$title" Sources >/dev/null 2>&1; then
            fail "${GLOSSARY}:${line_no}" "B 组标题未在 Sources/**/*.swift 中出现字面量: [${title}]（请同步界面文案或术语表）"
          fi
          ;;
      esac
    fi
  done < "$GLOSSARY"
}

# ---------------------------------------------------------------------------
# ③ 禁用词：从 CONTEXT.md 的 _Avoid_ 行提取，不得出现在三份用户文档
# ---------------------------------------------------------------------------
# 短 ASCII 单词（len<8）易与合法术语重叠（如 Loss 出现在 Stop Loss），跳过。
# 同行否定说明（不是/没有...）视为释义而非回用，跳过。

is_short_ascii_word() {
  local t=$1
  case "$t" in
    *[!A-Za-z0-9./]*) return 1 ;;
    [A-Za-z]*) ;;
    *) return 1 ;;
  esac
  if [ ${#t} -lt 8 ]; then
    return 0
  fi
  return 1
}

# 0 = 否定语境，应跳过
line_negates_term() {
  local line=$1
  local term=$2
  local prefix
  case "$line" in
    *"${term}"*) ;;
    *) return 1 ;;
  esac
  prefix=${line%%"${term}"*}
  case "$prefix" in
    *不是*|*没有*|*不要*|*并非*|*而非*|*禁止*|*避免*|*禁用*|*绝非*|*绝不是*)
      return 0
      ;;
  esac
  return 1
}

# 是否含 CJK（用字符类外的字节启发式：非纯 ASCII 打印字符且非常见标点的多字节）
term_has_cjk() {
  # 若包含非 ASCII 字节则当 CJK/多字节处理（子串匹配）
  printf '%s' "$1" | LC_ALL=C grep -q '[^ -~]'
}

# 0 = 命中
term_matches_line() {
  local term=$1
  local line=$2
  local rest prefix suffix before after

  if term_has_cjk "$term"; then
    case "$line" in
      *"${term}"*) return 0 ;;
      *) return 1 ;;
    esac
  fi

  # 多词：子串
  case "$term" in
    *' '*)
      case "$line" in
        *"${term}"*) return 0 ;;
        *) return 1 ;;
      esac
      ;;
  esac

  # 单词：ASCII 词边界
  rest=$line
  while :; do
    case "$rest" in
      *"${term}"*) ;;
      *) return 1 ;;
    esac
    prefix=${rest%%"${term}"*}
    suffix=${rest#*"${term}"}
    if [ -z "$prefix" ]; then
      before=
    else
      before=$(printf '%s' "$prefix" | sed 's/.*\(.\)$/\1/')
    fi
    if [ -z "$suffix" ]; then
      after=
    else
      after=$(printf '%s' "$suffix" | sed 's/^\(.\).*/\1/')
    fi
    # before/after 为边界字符（空或非 [A-Za-z0-9_]）
    case "$before" in
      [A-Za-z0-9_]) rest=$suffix; continue ;;
    esac
    case "$after" in
      [A-Za-z0-9_]) rest=$suffix; continue ;;
    esac
    return 0
  done
}

check_avoid_terms() {
  info "③ 检查禁用词（CONTEXT.md _Avoid_）..."
  if [ ! -f "$CONTEXT" ]; then
    fail "${CONTEXT}:0" "领域词汇表不存在，无法提取禁用词"
    return 0
  fi

  local tmp_terms tmp_hits
  tmp_terms=$(mktemp -t fa_avoid.XXXXXX)
  tmp_hits=$(mktemp -t fa_avoid_hits.XXXXXX)
  # 异常退出时也清掉临时文件
  trap 'rm -f "$tmp_terms" "$tmp_hits"' EXIT

  local line payload part term old_ifs
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      _Avoid_:*)
        payload=${line#_Avoid_:}
        payload=$(trim "$payload")
        old_ifs=$IFS
        IFS=,
        # shellcheck disable=SC2086
        set -- $payload
        IFS=$old_ifs
        for part in "$@"; do
          term=$(trim "$part")
          if [ -z "$term" ]; then
            continue
          fi
          if is_short_ascii_word "$term"; then
            continue
          fi
          printf '%s\n' "$term"
        done
        ;;
    esac
  done < "$CONTEXT" | sort -u > "$tmp_terms"

  local file hit_line body line_no
  for file in "$README" "$GUIDE" "$GLOSSARY"; do
    if [ ! -f "$file" ]; then
      fail "${file}:0" "用户文档不存在，无法检查禁用词"
      continue
    fi
    while IFS= read -r term || [ -n "$term" ]; do
      [ -z "$term" ] && continue
      # 固定字符串缩小候选行（避免子 shell，保证 failures 可累计）
      grep -n -F -e "$term" "$file" > "$tmp_hits" 2>/dev/null || true
      if [ ! -s "$tmp_hits" ]; then
        continue
      fi
      while IFS= read -r hit_line || [ -n "$hit_line" ]; do
        [ -z "$hit_line" ] && continue
        line_no=${hit_line%%:*}
        body=${hit_line#*:}
        if term_matches_line "$term" "$body"; then
          if line_negates_term "$body" "$term"; then
            continue
          fi
          fail "${file}:${line_no}" "出现禁用词 [${term}]（来自 CONTEXT.md _Avoid_；请改用规范术语）"
        fi
      done < "$tmp_hits"
    done < "$tmp_terms"
  done

  rm -f "$tmp_terms" "$tmp_hits"
  trap - EXIT
}

# ---------------------------------------------------------------------------
# ④ 行数：README <= 120
# ---------------------------------------------------------------------------
check_readme_lines() {
  info "④ 检查 README 行数..."
  if [ ! -f "$README" ]; then
    fail "${README}:0" "README 不存在"
    return 0
  fi
  local n
  n=$(wc -l < "$README" | tr -d ' ')
  if [ "$n" -gt "$README_MAX_LINES" ]; then
    fail "${README}:${n}" "README 共 ${n} 行，超过上限 ${README_MAX_LINES} 行（请继续瘦身或迁入 docs/GUIDE.md）"
  else
    info "   README 共 ${n} 行（上限 ${README_MAX_LINES}）"
  fi
}

# ---------------------------------------------------------------------------
main() {
  info "=== FA_desktop 文档检查 ==="
  check_links
  check_glossary_b_titles
  check_avoid_terms
  check_readme_lines

  if [ "$failures" -gt 0 ]; then
    printf '\n文档检查失败：共 %s 处问题。请按上方文件:行号修复后重跑:\n  %s\n' \
      "${failures}" "./Scripts/check_docs.sh" >&2
    exit 1
  fi
  info ""
  info "文档检查通过（链接 / B 组术语 / 禁用词 / README 行数）。"
  exit 0
}

main "$@"
