# talosctx -- show/switch the "current" Talos cluster of this repo.
# kubectx-style, for talosctl/talm: "current" = whatever TALOSCONFIG
# points at. Source this from your ~/.bashrc:
#
#   source ~/talos01/scripts/talosctx.sh
#   # optional, put the cluster in your prompt:
#   PS1='$(talosctx_prompt)'"$PS1"
#
#   talosctx              # list clusters, current one marked with *
#   talosctx test02       # switch (exports TALOSCONFIG for this shell)
#   talosctx -            # switch back to the previous one
#   talosctx --show       # current cluster + endpoints from its talosconfig
#
# Works in bash and zsh. Only affects the current shell (it's an env
# var); each terminal can point at a different cluster.

_TALOSCTX_REPO="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")/.." && pwd)"

talosctx_current() {
  case "${TALOSCONFIG:-}" in
    "$_TALOSCTX_REPO"/clusters/*/talosconfig)
      local c="${TALOSCONFIG#"$_TALOSCTX_REPO"/clusters/}"
      printf '%s\n' "${c%%/*}" ;;
    "") return 1 ;;
    *) printf '%s\n' "(external: $TALOSCONFIG)" ;;
  esac
}

talosctx_prompt() {
  # e.g.:  [talos:test02]  -- empty when nothing selected
  local c
  c="$(talosctx_current 2>/dev/null)" || return 0
  printf '[talos:%s] ' "$c"
}

talosctx() {
  local repo="$_TALOSCTX_REPO" cur target
  cur="$(talosctx_current 2>/dev/null)"

  case "${1:-}" in
    "" )
      local d name
      for d in "$repo"/clusters/*/; do
        [ -f "$d/Chart.yaml" ] || continue
        name="$(basename "$d")"
        if [ "$name" = "$cur" ]; then printf '* %s\n' "$name"; else printf '  %s\n' "$name"; fi
      done
      [ -n "$cur" ] || echo "(none selected -- talosctx <name>)"
      return 0 ;;
    --show )
      if [ -z "$cur" ]; then echo "no cluster selected"; return 1; fi
      echo "cluster:     $cur"
      echo "talosconfig: $TALOSCONFIG"
      awk '/^\s*endpoints:/{f=1;next} f&&/^\s*-/{print "endpoint:    "$2;next} f{exit}' "$TALOSCONFIG" 2>/dev/null
      return 0 ;;
    - )
      target="${_TALOSCTX_PREV:-}"
      [ -n "$target" ] || { echo "talosctx: no previous cluster" >&2; return 1; } ;;
    * )
      target="$1" ;;
  esac

  local dir="$repo/clusters/$target"
  if [ ! -f "$dir/Chart.yaml" ]; then
    echo "talosctx: no cluster '$target' (see: talosctx)" >&2
    return 1
  fi
  if [ ! -f "$dir/talosconfig" ]; then
    echo "talosctx: $dir/talosconfig missing (encrypted-only checkout?)" >&2
    echo "          decrypt it first:  (cd clusters/$target && talm init --decrypt)" >&2
    return 1
  fi
  _TALOSCTX_PREV="$cur"
  export TALOSCONFIG="$dir/talosconfig"
  echo "switched to $target (TALOSCONFIG=$TALOSCONFIG)"
}

# bash completion: cluster names + flags
if [ -n "${BASH_VERSION:-}" ]; then
  _talosctx_complete() {
    local cand
    cand="$(cd "$_TALOSCTX_REPO/clusters" 2>/dev/null && ls -d */ 2>/dev/null | tr -d /)"
    COMPREPLY=($(compgen -W "$cand --show -" -- "${COMP_WORDS[COMP_CWORD]}"))
  }
  complete -F _talosctx_complete talosctx
fi
