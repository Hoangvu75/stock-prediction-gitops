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
