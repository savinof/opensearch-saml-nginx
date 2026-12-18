# Deploy the SAML gateway with CloudFormation

Use this path instead of manually creating the domain, DNS records, proxies and ALB. It creates a **new** two-node OpenSearch 2.19 domain, an internet-facing HTTPS ALB, two private Amazon Linux 2023 proxies in an Auto Scaling group, security groups and split DNS. The architecture diagram shows one logical proxy tier. Each proxy is a t3.micro. Each t3.small.search node has 10 GiB of gp3 storage. Size the cluster for your workload before deploying.

**Charges apply.** Use a sandbox. The domain and its security group survive normal stack deletion. See cleanup below.

## Inputs you manage

- Use AWS CLI v2, Python 3, Bash and credentials for the intended sandbox in a commercial AWS Region. Check the service-linked roles for OpenSearch VPC domains, Elastic Load Balancing and Auto Scaling. Pre-create them or ensure the appropriate creation permissions. Allow deployment access to the public SSM AMI parameter.
- Prepare an existing VPC with Amazon DNS enabled and two public and two private subnets in matching, distinct Availability Zones. Public subnets need an internet gateway. Private proxies need outbound DNS and HTTPS to Amazon Linux repositories and CloudFormation, for example through NAT. Reserve enough free IPs for OpenSearch and updates.
- Supply existing **different** public and private Route 53 parent zones. Associate the private zone with the VPC. Choose an unused lowercase hostname below both zones without a trailing dot. Use a matching issued ACM certificate in the same Region. Check for conflicting DNS records first.
- Choose the smallest approved viewer IPv4 CIDR. Use an existing private administration host security group and a dedicated IAM administrator role you can assume there. Keep this security group off untrusted instances.
- Create the customer-managed SAML application as in [step 1](../README.md#1-create-the-identity-provider-application). Download the trusted IdP metadata to a local file outside Git. The [SSO application resource](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-sso-application.html) targets OAuth applications. Manage SAML assignments and attributes in IAM Identity Center.

## Prepare and inspect the change set

Run from the repository root. Set all shell variables below to your own values. Use four distinct subnet IDs. Pair public and private A in one zone and public and private B in another. Zone IDs omit the hostedzone prefix. DOMAIN is a new OpenSearch domain name, distinct from the DNS hostname.

```bash
(
  set -eu
  export AWS_DEFAULT_REGION="${REGION:?}"
  aws sts get-caller-identity
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  python3 cloudformation/build.py "${IDP_XML_PATH:?}" > "$work/stack.yaml"
  aws cloudformation deploy --no-execute-changeset \
    --stack-name "${STACK:?}" --template-file "$work/stack.yaml" \
    --parameter-overrides \
    Vpc="${VPC_ID:?}" PublicSubnetA="${PUBLIC_A:?}" PublicSubnetB="${PUBLIC_B:?}" \
    PrivateSubnetA="${PRIVATE_A:?}" PrivateSubnetB="${PRIVATE_B:?}" \
    PublicZone="${PUBLIC_ZONE_ID:?}" PrivateZone="${PRIVATE_ZONE_ID:?}" Hostname="${DASHBOARD_HOST:?}" \
    CertificateArn="${CERT_ARN:?}" ViewerCidr="${VIEWER_CIDR:?}" \
    AdminRoleArn="${ADMIN_ROLE_ARN:?}" AdminSecurityGroup="${ADMIN_SG_ID:?}" DomainName="${DOMAIN:?}"
)
```

The builder embeds the XML, its entity ID and the versioned NGINX configuration. Never deploy the source template directly. Stack readers can see IdP metadata. Use only a verified export without private keys. For rendered templates above 51,200 bytes add `--s3-bucket` with a private deployment bucket in the same Region.

Inspect the returned change set in the CloudFormation console, especially replacements and CIDRs. Execute it there when ready. Each proxy signals after a local HTTPS health check. CloudFormation waits for both signals before publishing the public alias. Signals do not test SAML or upstream connectivity. Inspect cloud-init output if bootstrap times out. The VPC domain policy permits unsigned HTTP operations for browser SAML. The security groups constrain network access and fine-grained access control enforces authorization.

## Finish access and verify

1. Compare the stack outputs with **View SAML details** on the custom endpoint. Use **Audience** for the SP entity ID and either **SpInitiatedAcs** or **IdpInitiatedAcs** for the chosen login flow. Use the domain console's exact values if they differ.
2. Follow [step 3](../README.md#3-complete-saml-trust-and-authorize-viewers) for Subject, Role, application assignments and viewer permissions. From the administration host, sign OpenSearch Security API requests to **PrivateAdminEndpoint** using the administrator role and SigV4 service `es`. Preserve existing mappings.
3. Check both ALB targets are healthy. Resolve the hostname from inside and outside the VPC. Test **DashboardsUrl** from the approved network, including a viewer without admin privileges and an unassigned user.
4. Rebuild and review a new change set after changes to the IdP metadata, proxy settings or image. Keep the ACM and IdP certificates current. Replace proxy instances before their one-year local certificates expire.

## Cleanup

Remove test assignments and the SAML application when no longer needed. Back up data before deleting infrastructure. Delete the stack in CloudFormation and check its events. On normal deletion the stack removes the two DNS records, proxies, ALB and ingress rules. **The retained OpenSearch domain continues billing** and loses the stack-managed access rules. For a disposable sandbox, separately delete the retained domain after verifying its name and backups. Once its network interfaces disappear, delete its retained security group. Check for retained replacements, shared NAT costs and deployment artifacts. Existing VPC resources, zones, ACM certificate and IAM role remain under your control.

## Offline validation

Install `cfn-lint==1.64.0` in a Python virtual environment and run `bash tests/check-stack.sh`. CI checks the rendered template, bootstrap shell syntax and exact proxy configuration using synthetic metadata. No AWS credentials are needed.
