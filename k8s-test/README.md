# k8s-test

Manual, throwaway test manifests. **Never reference this directory from a Flux
Kustomization.** It is excluded from Flux via `/.sourceignore`.

Several manifests here are deliberately insecure (hostNetwork pods,
`pod-security.kubernetes.io/enforce: privileged` namespaces, `:latest` images,
`netshoot`). Apply them by hand, then delete them:

    kubectl delete -f <file>      # and delete the test namespace afterwards
