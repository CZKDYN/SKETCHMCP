# Security and review limits

This source snapshot is for review. It does not establish production readiness or authorize installation, signing or redistribution of a native package.

## Trust boundary

* The Python process speaks MCP over stdio. The native listener is started explicitly and binds to IPv4 loopback. Keep the operating system profile, local applications and in-process extensions trusted. The channel is local and authenticated. It does not provide confidentiality against another process running as the same user.
* Treat names, images and attributes in a model as untrusted data. Client requests and returned paths, details or images can leave the workstation through the client. Do not include secrets, private models, logs, screenshots or credentials in public reports.
* Preserve operating system protections and the SketchUp extension loading policy. Never automate a user grant. Editing, camera access and one-use deletion authorization are separate. For inspections, the process-level audit-only guard provides additional restrictions. It cannot restrict unrelated extensions.
* Verify model identity, revision and full occurrence path before using inspection results. Stop on ambiguity. Keep originals read-only. For any lost acknowledgement reconcile the recorded operation ID and actual state first. A timeout cannot prove rollback.
* The extension's emergency stop revokes access and closes the listener. An already executing synchronous host call may finish before the stop takes effect.

## Dependency tracking

The lock pins Pillow 13.0.0. The [upstream advisory](https://github.com/python-pillow/Pillow/security/advisories/GHSA-rr9w-vmjp-9cg9) concerns ImageMath operations. The adapter and scripts do not directly reference that API. A regression check guards direct use. Review the patched package and rerun image and integration tests before promotion. An absence of direct references cannot rule out transitive exposure.

## Reporting

Use an owner-approved private channel for security findings. Include the software version, affected tool, expected behavior and a minimal synthetic description. Keep identifying data and private artifacts out of public issues.
