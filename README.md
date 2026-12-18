# OpenSearch Dashboards with IAM Identity Center and NGINX

**[Deploy with CloudFormation](cloudformation/README.md)** for a new domain and two private proxy instances, or follow the manual steps below. Both paths use the same NGINX configuration.

Give assigned users browser access to Amazon OpenSearch Dashboards in a VPC. An internet-facing Application Load Balancer (ALB) forwards HTTPS to a private EC2 instance running NGINX. OpenSearch validates SAML assertions from IAM Identity Center and enforces index and tenant permissions. NGINX forwards the SAML exchange and limits the exposed paths.

![Browser access through a public ALB and private NGINX to OpenSearch](doc/architecture.svg)

**1** Public DNS routes viewers to the ALB. **2** The ALB forwards encrypted traffic to the proxy. **3** The proxy resolves the same hostname privately and verifies the OpenSearch certificate. [Download the editable draw.io diagram](doc/architecture.drawio) · [Artwork and editing notes](doc/diagram-notes.md)

### Browser sign-in from Dashboards

```mermaid
sequenceDiagram
    participant B as Browser
    participant P as ALB and NGINX
    participant D as OpenSearch Dashboards
    participant I as IAM Identity Center
    B->>P: GET /_dashboards/
    P->>D: Forward request over HTTPS
    D-->>P: SAML authentication redirect
    P-->>B: Redirect to identity provider
    B->>I: Authenticate or reuse an existing session
    I-->>B: Form with signed SAML response
    B->>P: POST to the custom hostname ACS
    P->>D: Forward SAML response
    D->>D: Validate assertion and map backend roles
    D-->>P: Session cookie and redirect
    P-->>B: Return session and redirect
    B->>P: Request dashboard with session cookie
    P->>D: Forward authenticated request
    D-->>P: Content allowed by mapped roles
    P-->>B: Dashboard
```

The browser carries the assertion to the assertion consumer service (ACS). IAM Identity Center does not need a connection into the VPC.

## Before you start

- Choose a public hostname such as `opensearch.example.com`. Replace every occurrence in the [NGINX configuration](nginx/dashboards.conf) and commands. This guide targets Amazon Linux 2023 and the `/_dashboards/` path.
- Use a public Route 53 hosted zone and an issued ACM certificate covering the hostname in the same AWS Region as the ALB and OpenSearch.
- Prepare two public subnets in different Availability Zones, private subnets, VPC DNS support and DNS hostnames. Provide outbound package access for the proxy and a management path such as Session Manager.
- Configure IAM Identity Center and retain a separate IAM administrator role with private access to the domain. The manual example creates billable resources and uses one proxy instance. For availability, run proxies in multiple zones.

## 1. Create the identity provider application

In IAM Identity Center, add a customer-managed SAML 2.0 application. Download the IdP metadata XML. If the console requires an audience and ACS URL, enter temporary values and leave the application unassigned until step 3.

![Creating a customer-managed application](images/saml-application.png)
![Downloading IdP metadata](images/sso-metadata.png)

## 2. Configure OpenSearch and network boundaries

Create a VPC domain with a custom endpoint matching the chosen hostname and ACM certificate. Enable HTTPS, encryption at rest, node-to-node encryption and fine-grained access control. Use the separate administrator role for the IAM master user. Choose a domain access policy compatible with browser SAML requests, such as **Only use fine-grained access control**. Restrict connectivity through these security groups.

| Destination | Allow inbound TCP 443 from |
| --- | --- |
| Public ALB | Approved viewer networks |
| Private EC2 proxy | ALB security group |
| OpenSearch domain | Proxy security group and any separately approved administration path |

Enable SAML in OpenSearch, import the IdP XML and set **Roles key** to `Role`. If configuring a SAML master user or backend role, reserve it for a dedicated administrator or admin group ID. Never use the viewer group for this setting.

![OpenSearch custom endpoint](images/custom-endpoint.png)

## 3. Complete SAML trust and authorize viewers

Open **Security → View SAML details** on the domain. Use the values for the custom hostname. Copy the full strings exactly, including paths and any trailing slash.

| IAM Identity Center field | Value |
| --- | --- |
| Application SAML audience | OpenSearch **SP entity ID** |
| Application ACS URL | OpenSearch **SSO URL (service provider initiated)** for users starting at Dashboards |
| Subject | `${user:email}` with format `unspecified` |
| Role | `${user:groups}` with format `unspecified` |

For access starting at the IAM Identity Center portal, use the **IdP initiated** SSO URL instead. The application screenshot shows this variant. The IdP entity ID identifies IAM Identity Center and belongs in the provider metadata.

![OpenSearch SSO URLs](images/os-saml.png)
![IdP-initiated ACS and application audience](images/app-metadata.png)
![Subject and group mappings](images/attribute-mappings.png)

Assign the intended group to the application. Using administrative access, map its **group ID** as a backend role in OpenSearch Security to the Dashboards access role for your version and a limited role for the required indices and tenant. Check existing mappings before editing. Assignment alone does not grant data access.

## 4. Configure private DNS before publishing the hostname

Associate a private Route 53 hosted zone for the parent domain with the proxy VPC. Create a CNAME for `opensearch.example.com` pointing to the generated VPC domain hostname without a scheme or path. Reuse an existing zone when possible. A private zone shadows public records beneath it, so account for other hostnames before creating one.

![Private hosted zone](images/private-hosted-zone.png)
![Generated OpenSearch domain endpoint](images/os-endpoint.png)

On the proxy, verify that the custom name resolves to the private domain addresses. Resolving to the public ALB would create a forwarding loop.

```bash
getent ahostsv4 opensearch.example.com
openssl s_client -connect opensearch.example.com:443 -servername opensearch.example.com \
  -verify_hostname opensearch.example.com -verify_return_error </dev/null
```

## 5. Install the reverse proxy

Use a fresh private EC2 instance. Run from the repository root with the hostname changed in the configuration. The example generates a self-signed target certificate for the ALB-to-proxy hop. ALB encrypts this hop without validating the target certificate. Manage certificate renewal and keep the key private.

```bash
sudo dnf install -y nginx openssl ca-certificates
sudo install -d -m 0755 /etc/pki/nginx
sudo openssl req -x509 -nodes -days 365 -newkey rsa:2048 -subj /CN=dashboard-proxy \
  -keyout /etc/pki/nginx/dashboard.key -out /etc/pki/nginx/dashboard.crt
sudo chmod 600 /etc/pki/nginx/dashboard.key
sudo install -m 0644 nginx/dashboards.conf /etc/nginx/conf.d/dashboards.conf
sudo nginx -t
sudo systemctl enable --now nginx
sudo systemctl reload nginx
```

The proxy refreshes DNS every minute through the VPC resolver. It sends the custom hostname as Host and SNI and verifies the upstream certificate. Keep the private DNS record in place.

## 6. Publish and test

1. Register the proxy in an HTTPS target group on port 443. Set the health check to HTTPS `/health` with expected status 200. This checks NGINX availability only.
2. Create the ALB in the two public subnets. Attach the ACM certificate to an HTTPS listener on 443 with a modern TLS policy and forward to the target group.
3. Once the target is healthy, create a public Route 53 A alias for the chosen name targeting the ALB. Verify the public and private DNS answers from their respective networks.
4. For SP-initiated login, visit `https://opensearch.example.com/_dashboards/` in a private window. For IdP-initiated login, launch the assigned portal tile. Confirm the expected tenant and read-only access. Verify an unassigned user cannot access the application.

| Symptom | Check |
| --- | --- |
| SAML validation error | Compare the audience to the SP entity ID and match ACS to the login flow |
| Login succeeds but access is denied | Verify the Role attribute, group ID mapping and tenant permissions |
| Healthy ALB but 502 from Dashboards | Inspect NGINX error logs, VPC DNS, certificate chain and proxy-to-domain connectivity |

## Local checks and cleanup

Run `bash tests/check-nginx.sh` with NGINX, Bash, curl and OpenSSL on Linux. GitHub Actions runs the same loopback HTTPS checks on pull requests and pushes to main. Live DNS, upstream TLS and SAML require a sandbox.

After testing, remove the public alias, ALB, target group, proxy and test application. Back up any data you need before deleting a test domain. Remove only dedicated DNS records, zones and networking resources. Check for ongoing charges.

[AWS SAML configuration](https://docs.aws.amazon.com/opensearch-service/latest/developerguide/saml.html) · [VPC domain DNS guidance](https://docs.aws.amazon.com/opensearch-service/latest/developerguide/vpc.html)
