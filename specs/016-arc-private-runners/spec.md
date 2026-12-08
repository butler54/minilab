# Feature Specification: Private GitHub runners for fullsend on private repos

**Feature Branch**: `016-arc-private-runners`

**Created**: 2026-12-08

**Status**: Draft

**Input**: User description: "As a developer I want private access to github runners to enable the use of fullsend on private repos. Deploy github action runner controller to achieve this, compatiable with fullsend. This validated pattern repo: https://github.com/robbybrodie/fullsend has integrated fullsend with ARC. Learn from this repo. We want the minimum viable port of this code to our pattern without a wholescale rewrite of the pattern. DO use full codebase to do research. Don't just rely on documentation. DO be aware of the tight resource constraints on the minilab cluster. DO NOT make any assumptions. If you are missing context, or structure explanation, stop and ask/grill me. DO STOP if you hit a fundamental blocker."

## Clarifications

### Session 2026-12-08

- Q: Which GitHub scope should the runner scale set register against? → A: **Organization `tempest-concorde`** — one org-level runner scale set, limited by a dedicated GitHub runner group to approved private repositories. Repo-level runners under the `butler54` user account are out of scope.
- Q: How should runner pods authenticate to the existing OpenShell gateway? → A: **Enable mTLS for a dedicated runner identity** and keep OIDC for human users. The runner receives a certificate-backed standard-user identity only (never admin); human CLI/browser OIDC login must keep working without a certificate.
- Q: What is the minimum viable port boundary, and how is the runner image provided? → A: **ARC only, official pinned `actions-runner` image.** Do not add an on-cluster runner-image BuildConfig or port the reference dispatcher/tenant stack. If a required tool cannot be supplied without a custom image, stop and raise an issue with `butler54/containers`; do not solve it inside this pattern.

## Scope Boundary

**In scope**: the GitHub Actions Runner Controller (ARC) controller, one organization-scoped runner scale set for `tempest-concorde`, the runner service identity and security binding, the GitHub App credential path, the runner's optional-mTLS path to the existing OpenShell gateway, resource guardrails for the 8-CPU single-node lab, a private-repo compatibility gate for fullsend, and the runbook/tests required to rebuild the capability from Git.

**Out of scope**: custom runner or sandbox images; the reference repo's dispatcher, tenant reconciler, GitHub App webhook endpoint, per-tenant namespaces/quotas, or multi-tenant model; changes to upstream fullsend; inference/EnMaaS credential provisioning for fullsend runs; upgrades to the OpenShell gateway version or the Keycloak-to-dex migration; runner scale sets for repositories outside `tempest-concorde`; more than one concurrent runner.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A private org repo gets a cluster runner (Priority: P1)

As an organization member, I want an approved private repository in `tempest-concorde` to run its GitHub Actions jobs on the lab cluster, so that private-repo automation does not depend on GitHub-hosted runner minutes or send repository code to a hosted runner.

**Why this priority**: This is the minimum capability the feature exists to provide. Without a registered, selectable runner that a private org repo can actually use, nothing about fullsend on private repos is possible.

**Independent Test**: In an approved private repository, run a workflow whose job selects the cluster runner. The job is assigned to a runner pod in the cluster, completes successfully, and the runner pod disappears after the queue drains — with no GitHub-hosted runner used.

**Acceptance Scenarios**:

1. **Given** an approved private repository in `tempest-concorde`, **When** its workflow requests the cluster runner label, **Then** GitHub assigns the job to a runner registered from the lab cluster and the job completes.
2. **Given** the job has finished and no further jobs are queued, **When** the scale-down window elapses, **Then** no idle runner pod remains and the scale set reports zero runners.
3. **Given** a repository outside the approved runner group, **When** it requests the cluster runner label, **Then** GitHub does not assign the job to the lab runner.

---

### User Story 2 - fullsend runs on a private repo (Priority: P1)

As a developer, I want a fullsend-triggered job in a private org repository to execute on the cluster runner and use the cluster's OpenShell gateway, so that fullsend's agent path works on private code without an interactive login or a hosted runner.

**Why this priority**: This is the user-facing outcome. A generic self-hosted runner is not enough; the runner must satisfy fullsend's self-hosted execution contract and reach the gateway with a machine identity.

**Independent Test**: Invoke fullsend's reusable workflow from an approved private repo with the cluster runner selected. The runner installs/uses the required host-side tooling, resolves the gateway without opening a browser, creates a sandbox through the gateway, and executes a no-op/echo command in it. When an inference provider is configured, an agent stage also completes and produces its normal output.

**Acceptance Scenarios**:

1. **Given** an approved private repo with a fullsend workflow, **When** the workflow selects the cluster runner, **Then** fullsend's install/tool-preparation steps complete on the runner without a custom image and without `sudo`-dependent failure.
2. **Given** the runner job needs the OpenShell gateway, **When** it creates a sandbox, **Then** the gateway authenticates the runner by its certificate identity, the sandbox is created in the cluster, and no browser or device-code login occurs.
3. **Given** the runner's certificate identity is used, **When** it calls the gateway, **Then** its authority is the standard user role only; it cannot perform admin-only gateway operations.
4. **Given** the inference provider is not configured for the test repo, **When** the compatibility gate runs, **Then** the sandbox creation/execution proof still passes and the missing inference configuration is reported as the only remaining gap.

---

### User Story 3 - The capability is GitOps-rebuildable and resource-safe (Priority: P2)

As the lab operator, I want the controller, scale set, identities, and gateway change declared in Git with no secret material and a bounded idle footprint, so that the capability survives a rebuild and cannot quietly consume the single node.

**Why this priority**: The house constitution makes Git the source of truth and the lab has an 8-CPU node. A runner that works once but cannot be rebuilt, leaks a credential, or idles at multiple replicas is not acceptable.

**Independent Test**: Rebuild the cluster from Git after the documented external prerequisites, then verify the runner registers, jobs run, idle resource requests stay within budget, and `git` contains no GitHub App key, client certificate, or gateway token.

**Acceptance Scenarios**:

1. **Given** the documented GitHub App, runner group, and vault entries exist, **When** the pattern is re-applied from Git, **Then** the runner registers without a manual cluster mutation.
2. **Given** no jobs are queued, **When** the cluster is idle, **Then** the feature adds only the controller/listener footprint and no runner pod.
3. **Given** the feature is deployed, **When** the repository is scanned, **Then** no private key, client certificate, GitHub token, or gateway credential is present in Git.
4. **Given** a human operator uses the OpenShell CLI, **When** they log in with OIDC and no client certificate, **Then** the login still works and no unauthenticated gateway mode is enabled.

---

### Edge Cases

- **Runner group missing or not shared with the repository**: the scale set must fail closed and report a clear registration error; it must not fall back to a group that all org repos can use.
- **GitHub App key rotation, revocation, or installation removal**: the runner must stop registering and surface the failure; the credential path must allow rotation by updating the vault entry and letting the secret sync, without editing a manifest.
- **Gateway certificate rotation or CA change**: existing runner pods may hold the old certificate; the next runner pod must receive the renewed certificate, and a CA rotation that invalidates the runner certificate must be detected by the compatibility gate.
- **Two jobs queued at once**: the second job waits for GitHub's queue; it must not cause a second concurrent runner, and it must not fail because of a race in the listener.
- **Node pressure or unschedulable runner**: the job stays queued/pending with a visible reason; the feature must not overcommit the node or evict existing workloads.
- **OpenShell CLI version mismatch**: the runner must use the same 0.1.x protocol version as the deployed gateway; a fullsend-pinned newer CLI must not silently replace the matching client.
- **Host-side tool cannot be installed without a custom image or elevated privilege**: stop and record the blocker / open the `butler54/containers` issue; do not add a BuildConfig or loosen the runner's security context to work around it.
- **Untrusted code reaches the runner**: a public repository, a fork pull request, or a repository outside the approved group must never receive the runner or its gateway certificate. The runner group must exclude public repositories.
- **Gateway identity provider outage**: human OIDC login may fail, but the runner's certificate path must continue to authenticate and authorize as the standard user role.
- **Vault or external-secrets unavailable during bootstrap**: the runner must stay unregistered rather than start with a placeholder or empty GitHub App credential.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST deploy the GitHub Actions Runner Controller (controller and one runner scale set) as GitOps-reconciled workloads from exact-pinned external chart sources; no chart content may be vendored into this repository.
- **FR-002**: The system MUST use dedicated namespaces for the controller and the runners; no runner or controller workload may land in `default` or an existing application namespace.
- **FR-003**: The runner scale set MUST register at organization scope for `tempest-concorde` and MUST be restricted by a dedicated GitHub organization runner group to an explicitly approved set of private repositories.
- **FR-004**: The runner group MUST NOT allow public repositories, and the runner MUST NOT be available to repositories outside the approved set.
- **FR-005**: The runner MUST authenticate to GitHub with a GitHub App installation, never a personal access token. The App MUST have only the permissions required for organization self-hosted runners (administration and organization self-hosted runner management) plus the read permissions the controller needs; webhooks are not required.
- **FR-006**: The GitHub App credentials MUST be delivered from the pattern's vault/external-secrets path into the runner namespace; no private key, installation token, or App identifier may be committed to Git.
- **FR-007**: The runner MUST run as a non-root user under the minimal OpenShift security context that honors the official runner image's user and home directory. It MUST NOT use `privileged`, `anyuid`, `hostPath`, host namespaces, added capabilities, or cluster-admin.
- **FR-008**: The runner pod MUST use the official, pinned `actions-runner` image. This feature MUST NOT add a runner-image BuildConfig or any other custom runner image to the pattern.
- **FR-009**: The runner environment MUST provide the host-side dependencies fullsend's self-hosted contract assumes — at minimum the OpenShell CLI, `gh`, `jq`, and a Python `jsonschema` implementation meeting fullsend's floor — through a no-sudo bootstrap or preinstalled image content. The OpenShell CLI version MUST match the deployed gateway's 0.1.x protocol version.
- **FR-010**: The runner MUST expose a stable label (the scale-set name plus the `self-hosted` and `openshift` labels) that fullsend's `runner_image` input can select, so a consumer repo does not need a bespoke `runs-on` shape.
- **FR-011**: The runner MUST be configured with the cluster gateway endpoint and a pre-registered gateway profile so fullsend skips local Podman/gateway setup and never attempts an interactive login.
- **FR-012**: The existing OpenShell gateway MUST accept optional client-certificate authentication for the runner while continuing to accept OIDC-authenticated human users without a certificate. It MUST NOT enable unauthenticated user access.
- **FR-013**: The runner's certificate identity MUST map to the standard gateway user role only, never the admin role, and MUST be usable only by the runner service account (least-privilege secret read).
- **FR-014**: The runner service account MUST NOT have broad secret-read, namespace-administration, or cluster-administration rights. Its only cross-namespace read is the specific gateway client-certificate secret it needs.
- **FR-015**: The scale set MUST default to zero idle runners and MUST NOT exceed one concurrent runner, with explicit CPU and memory requests/limits sized for the 8-CPU single-node budget.
- **FR-016**: A private-repository compatibility gate MUST prove both (a) a job selected by the cluster runner label completes and (b) a fullsend-invoked job resolves the gateway by certificate and creates/executes in a sandbox without interactive login. If inference credentials are absent, the gate MUST still pass the sandbox proof and report inference as the remaining gap.
- **FR-017**: Every cluster-side change MUST be declared in Git and reconciled by Argo CD. Imperative steps are limited to one-time external prerequisites (creating the GitHub App, creating/updating the org runner group, and seeding vault values) and MUST be documented as idempotent runbook steps.
- **FR-018**: The feature MUST NOT change the gateway's OIDC issuer, audience, role mapping, or human login flow, and MUST NOT widen any existing security context constraint or RBAC beyond the runner's named service account.
- **FR-019**: Runner registration, job assignment, scale-to-zero, and gateway authentication outcomes MUST be observable through existing controller/runner logs and gateway audit records; the certificate identity used by the runner MUST be distinguishable in the gateway audit trail.
- **FR-020**: If the official runner image cannot satisfy the fullsend host-side contract without a custom image or elevated privilege, implementation MUST stop and record the blocker rather than weakening the security posture or adding an out-of-scope image build.

### Key Entities

- **Approved private repository set**: the `tempest-concorde` repositories allowed to use the runner group; the access boundary for private code.
- **Organization runner group**: the GitHub-side grouping that scopes which repositories may select the runner; also the control that excludes public repos.
- **GitHub App installation**: the machine identity and permissions the scale set uses to register runners and poll for jobs; credentials live in vault, not Git.
- **Runner scale set**: the registration/label identity GitHub assigns jobs to, with min/max sizing and a stable label for fullsend.
- **Runner service identity**: the Kubernetes service account and workload security context a runner pod runs under.
- **Gateway client identity**: the certificate-backed standard-user identity the runner uses for OpenShell operations; distinct from human OIDC identities.
- **Vault credential records**: the GitHub App key/ID/installation values (and any rotation state) stored outside Git.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: An approved private `tempest-concorde` repository can run a job on the cluster runner, and the job completes in under 10 minutes for a trivial workload.
- **SC-002**: A fullsend-invoked job creates and executes a no-op/echo command in a cluster sandbox through the gateway, with 3 consecutive successful runs and zero interactive login prompts.
- **SC-003**: With an empty job queue, zero runner pods remain within 2 minutes of the last job finishing, and the scale set never has more than one runner at a time.
- **SC-004**: At idle, the feature adds no more than 250m CPU requests and no more than 256Mi memory requests to the node relative to the pre-feature baseline.
- **SC-005**: Human OIDC CLI and browser login to the gateway still succeeds without a client certificate after the mTLS change, and no unauthenticated access path exists.
- **SC-006**: A repository scan finds zero private keys, client certificates, GitHub tokens, or gateway credentials in Git, and a negative test confirms the runner cannot read an unrelated secret in the gateway namespace.
- **SC-007**: After the documented external prerequisites exist, a rebuild from Git re-registers the runner and completes SC-001 without any manual cluster mutation.
- **SC-008**: A repository outside the approved runner group cannot obtain the runner, and a public repository can never select it.
- **SC-009**: The runner pod runs with zero privileged containers, zero added capabilities, zero host paths, and no cluster-admin binding.

## Dependencies

- Existing minilab OpenShell gateway, cert-manager, vault/external-secrets, and Argo CD.
- An organization owner able to create the GitHub App, create/update the runner group, and install the App on `tempest-concorde`.
- The deployed gateway version's 0.1.x client protocol; any gateway upgrade is a separate feature.
- Upstream fullsend's reusable workflow accepting a runner label/name through its `runner_image` input.

## Assumptions

- The `tempest-concorde` repositories that need the runner are private, and the runner group can be limited to an explicit list.
- The official `actions-runner` image runs as its non-root user under the `nonroot` security context and its home directory remains writable without a custom image.
- fullsend's documented self-hosted path supports a remote gateway selected by endpoint plus a pre-registered certificate profile, and skips local Podman setup when the endpoint is present.
- The gateway chart can accept optional client certificates and a certificate-to-user mapping through its supported configuration surface; the runner certificate can carry the standard user role while human OIDC users remain certificate-free.
- A custom runner image is not required for the minimum slice. If it becomes required, the work stops and an issue is raised with `butler54/containers` rather than adding a BuildConfig here.
- Inference/provider credentials for fullsend runs are configured per consumer repository and are outside this feature; the compatibility gate proves sandbox execution without them.
- The 8-CPU single-node baseline remains approximately 5011m CPU requests / 24162Mi memory requests, leaving roughly 3 CPU and 5Gi of request headroom for a single runner and the controller/listener.
- One-time GitHub App, runner-group, and vault operations are performed by an operator and recorded in the runbook; they are not automated by this feature.
- **Security exception**: the runner's mTLS certificate is a user-level gateway credential. Any job permitted on the runner can use it to create and operate sandboxes. The GitHub runner group is therefore a security boundary, not a convenience: it must contain only explicitly trusted private repositories, and it must never include public repositories or fork-PR workflows.
- **Upstream posture**: OpenShell documents mTLS user authentication as a local single-user mode. Enabling it on the shared minilab gateway alongside OIDC is a deliberate, reviewed exception for this feature; it must be limited to the runner certificate's standard-user role and revisited if the gateway adds a first-class service-identity flow.
