{{- /* default.certBundle: concat PEMs from spec.cert (inline), spec.certFiles
       and spec.certDir (*.pem, *.crt sorted). Paths relative to the cluster dir.
       Missing file fails the render. */ -}}
{{- define "default.certBundle" -}}
  {{- $root := .root -}}
  {{- $spec := .spec | default dict -}}
  {{- $parts := list -}}
  {{- with $spec.cert -}}
    {{- $parts = append $parts (. | toString | trim) -}}
  {{- end -}}
  {{- range $spec.certFiles -}}
    {{- $content := $root.Files.Get . -}}
    {{- if not $content -}}
      {{- fail (printf "certFiles: %q not found in the cluster project (paths are relative to clusters/<name>/)." .) -}}
    {{- end -}}
    {{- $parts = append $parts ($content | trim) -}}
  {{- end -}}
  {{- with $spec.certDir -}}
    {{- $found := dict -}}
    {{- range $path, $bytes := $root.Files.Glob (printf "%s/*.pem" (. | toString | trimSuffix "/")) -}}
      {{- $found = set $found $path ($bytes | toString) -}}
    {{- end -}}
    {{- range $path, $bytes := $root.Files.Glob (printf "%s/*.crt" (. | toString | trimSuffix "/")) -}}
      {{- $found = set $found $path ($bytes | toString) -}}
    {{- end -}}
    {{- if not $found -}}
      {{- fail (printf "certDir: no *.pem / *.crt files under %q in the cluster project." .) -}}
    {{- end -}}
    {{- range $path := keys $found | sortAlpha -}}
      {{- $parts = append $parts (get $found $path | trim) -}}
    {{- end -}}
  {{- end -}}
  {{- $parts | join "\n" -}}
{{- end -}}
