{{/* Refuse a canary that KServe or smoke-test cannot use, with a message a person can act on. */}}
{{- define "model.canary" -}}
{{- if .Values.canary }}
{{- $environment := required "set it in environments/<environment>.yaml, and render with --values" .Values.environment }}
{{- if ne $environment "prod" }}
{{- fail "canary is only for prod; smoke-test needs one version" }}
{{- end }}
{{- if not .Values.canary.version }}
{{- fail "canary.version is missing" }}
{{- end }}
{{- $version := required "set it in environments/<environment>.yaml, and render with --values" .Values.version }}
{{- if eq (printf "%v" .Values.canary.version) (printf "%v" $version) }}
{{- fail "canary.version equals version; change version, or pick another canary.version" }}
{{- end }}
{{- if not (hasKey .Values.canary "traffic") }}
{{- fail "canary.traffic is missing; it is a whole percentage from 1 to 99. 100 % means change version and remove canary" }}
{{- end }}
{{- $traffic := printf "%v" .Values.canary.traffic }}
{{- if not (regexMatch "^-?[0-9]+$" $traffic) }}
{{- fail (printf "canary.traffic must be a whole number from 1 to 99, got %s. 100 %% means change version and remove canary" $traffic) }}
{{- end }}
{{- $n := atoi $traffic }}
{{- if or (lt $n 1) (gt $n 99) }}
{{- fail (printf "canary.traffic must be from 1 to 99, got %d. 100 %% means change version and remove canary" $n) }}
{{- end }}
{{- end }}
{{- end }}

{{/* The spec that the jobs which test, check and promote a version share. */}}
{{- define "model.job" -}}
backoffLimit: 1
activeDeadlineSeconds: 900
template:
  spec:
    automountServiceAccountToken: false
    enableServiceLinks: false
    restartPolicy: Never
    securityContext:
      runAsNonRoot: true
      runAsUser: 10001
      runAsGroup: 10001
      seccompProfile: {type: RuntimeDefault}
    containers:
      - name: main
        image: {{ .image }}
        command: [stock-prediction]
        args: {{ toJson .args }}
        env:
          - {name: MLFLOW_TRACKING_URI, value: "http://mlflow.mlflow.svc"}
          - {name: HOME, value: /tmp}
          # LightGBM would otherwise start one thread per core of the node
          - {name: OMP_NUM_THREADS, value: "1"}
        {{- with .secret }}
        envFrom:
          - secretRef: {name: {{ . }}}
        {{- end }}
        volumeMounts:
          - {name: tmp, mountPath: /tmp}
        resources:
          requests: {cpu: 50m, memory: 300Mi}
          limits: {memory: 1Gi}
        securityContext:
          allowPrivilegeEscalation: false
          readOnlyRootFilesystem: true
          capabilities: {drop: [ALL]}
    volumes:
      - {name: tmp, emptyDir: {}}
{{- end }}
