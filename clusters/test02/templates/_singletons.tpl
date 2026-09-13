{{- /* Fragment merging for singleton document kinds (talm concatenates
       same-kind typed docs and Talos rejects duplicates, so each kind
       must be emitted exactly once). default.merged deep-merges the
       named fragment templates (each returns a YAML fragment or
       nothing) into one dict; the emitter patch prints the doc only
       when the result is non-empty. Fragments live next to the concern
       they belong to, the emitter owns the kind.
       Merge semantics (mustMergeOverwrite, later fragment wins):
       maps merge key-by-key, same scalar key is OVERWRITTEN silently,
       lists are REPLACED whole (not appended). Order fragments least
       to most specific, and keep each key owned by ONE fragment.
       Output key order is alphabetical (toYaml sorts). */ -}}

{{- define "default.merged" -}}
  {{- $ctx := .ctx -}}
  {{- $out := dict -}}
  {{- range .fragments -}}
    {{- $y := include . $ctx | trim -}}
    {{- if $y -}}
      {{- $out = mustMergeOverwrite $out (deepCopy (fromYaml $y)) -}}
    {{- end -}}
  {{- end -}}
  {{- toYaml $out -}}
{{- end -}}

{{- /* ---- KubeletConfig fragments ---- */ -}}

{{- define "default.kubelet.image" -}}
  {{- with .Values.registry.harbor -}}
image: {{ printf "%s/%s/kubelet:%s" . $.Values.registry.project $.Values.kubernetesVersion | quote }}
  {{- end -}}
{{- end -}}

{{- define "default.kubelet.extraArgs" -}}
  {{- with .Values.kubelet.extraArgs -}}
extraArgs:
    {{- range $k, $v := . }}
  {{ $k }}: {{ $v | quote }}
    {{- end }}
  {{- end -}}
{{- end -}}

{{- /* ---- KubeAPIServerConfig fragments ---- */ -}}

{{- define "default.apiserver.image" -}}
  {{- with .Values.registry.harbor -}}
image: {{ printf "%s/%s/kube-apiserver:%s" . $.Values.registry.project $.Values.kubernetesVersion | quote }}
  {{- end -}}
{{- end -}}

{{- define "default.apiserver.sans" -}}
  {{- $sans := list -}}
  {{- if .Values.certSANs.autoNodeHostnames -}}
    {{- range .Values.nodes -}}
      {{- if .controlPlane -}}
        {{- $sans = append $sans (.hostname | toString) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- range .Values.certSANs.extra -}}
    {{- $sans = append $sans (. | toString) -}}
  {{- end -}}
  {{- with ($sans | uniq) -}}
certExtraSANs:
    {{- range . }}
  - {{ . | quote }}
    {{- end }}
  {{- end -}}
{{- end -}}
