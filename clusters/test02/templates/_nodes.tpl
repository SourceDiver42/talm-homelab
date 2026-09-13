{{- /* default.thisNode: JSON of the nodes[] entry being rendered, matched via
       --set node=<hostname> or the live node addresses (lookup). Fails loudly
       when it cannot identify the node.
       default.nodeSubnets: every nodes[].address as /32 (or /128), one per
       line. Empty when firewall.includeNodes is false. */ -}}

{{- define "default.thisNode" -}}
  {{- $match := dict -}}
  {{- if .Values.node -}}
    {{- range .Values.nodes -}}
      {{- if eq (.hostname | toString) ($.Values.node | toString) -}}
        {{- $match = . -}}
      {{- end -}}
    {{- end -}}
    {{- if not $match -}}
      {{- fail (printf "values.yaml: --set node=%s does not match any nodes[].hostname." .Values.node) -}}
    {{- end -}}
  {{- else -}}
    {{- $live := list -}}
    {{- with (lookup "nodeaddress" "" "default") -}}
      {{- range .spec.addresses -}}
        {{- $live = append $live (. | toString | splitList "/" | first) -}}
      {{- end -}}
    {{- end -}}
    {{- with (lookup "addresses" "" "") -}}
      {{- range .items -}}
        {{- $live = append $live (.spec.address | toString | splitList "/" | first) -}}
      {{- end -}}
    {{- end -}}
    {{- range .Values.nodes -}}
      {{- if has (.address | toString | splitList "/" | first) $live -}}
        {{- $match = . -}}
      {{- end -}}
    {{- end -}}
    {{- if and .Values.nodes (not $match) -}}
      {{- if empty $live -}}
        {{- fail "cannot identify which nodes[] entry to render for: no live addresses (offline render, or a maintenance-mode node exposing none) and no node named, pass --set-string node=<hostname>." -}}
      {{- else -}}
        {{- fail (printf "values.yaml: the live node's addresses %v match no nodes[].address, add the node to values.yaml::nodes (scripts/new-node.sh does this), or pass --set node=<hostname> if it is still on a temporary maintenance-mode address." $live) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- if $match -}}
    {{- $match | toJson -}}
  {{- end -}}
{{- end -}}

{{- define "default.nodeSubnets" -}}
  {{- if .Values.firewall.includeNodes -}}
    {{- $out := list -}}
    {{- range .Values.nodes -}}
      {{- $ip := .address | toString | splitList "/" | first -}}
      {{- $out = append $out (ternary (printf "%s/128" $ip) (printf "%s/32" $ip) (contains ":" $ip)) -}}
    {{- end -}}
    {{- $out | uniq | join "\n" -}}
  {{- end -}}
{{- end -}}
