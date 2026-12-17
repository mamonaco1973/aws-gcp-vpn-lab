# AWS to GCP Site-to-Site VPN with BGP: No On-Premises Gear Required

A **site-to-site VPN** joins two private networks over the internet with
encrypted **IPsec** tunnels, so machines on each side reach each other by
private IP as if they were on one network. The usual tutorial needs a
firewall or router in a data centre to stand in for "on-premises". This lab
doesn't: **each cloud's managed VPN gateway is the other cloud's customer
device.**

| | AWS | GCP |
|---|---|---|
| Network | VPC **10.0.0.0/16** | VPC, advertised as part of **172.16.0.0/16** |
| VM subnet | 10.0.1.0/24 | 172.16.1.0/24 |
| VPN endpoint | virtual private gateway (ASN 64512) + **two** site-to-site VPN connections, two tunnels each | **HA VPN gateway** (two public IPs) + **Cloud Router** (ASN 64514) |
| The other side, as seen here | two customer gateways = the two GCP HA VPN interface IPs | external VPN gateway = AWS's four tunnel IPs |
| Routing | **BGP**, learned routes propagated into the subnet's route table | **BGP** on the Cloud Router |
| Test VM | Ubuntu 26.04, private, reached with **SSM** | Ubuntu 26.04, private, reached with **SSH over IAP** |

The address spaces are picked to be told apart at a glance: **anything
10.x is AWS, anything 172.16.x is GCP.**

Neither network has any other way out. The AWS VPC has **no internet
gateway and no NAT**; SSM reaches the VM through VPC endpoints. The GCP VM
has **no external IP and there is no Cloud NAT**; the scripts reach it with
SSH through IAP's TCP forwarding. Each VM answers on port 80 with one line,
`Hello from AWS` or `Hello from GCP`, served by the `python3` already on
the Ubuntu image, so nothing is installed.

It uses **Terraform** and a few shell scripts to build, prove and tear down
the lab.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="architecture-dark.svg">
  <img alt="An AWS VPC, 10.0.0.0/16, and a GCP VPC, 172.16.0.0/16, each with one private Ubuntu VM serving a page on port 80. The AWS site-to-site VPN on a virtual private gateway and the GCP HA VPN gateway with its Cloud Router are joined by four IPsec tunnels, each carrying a BGP session: two AWS VPN connections, one to each of the HA VPN gateway's two interfaces. The workstation runs Terraform and validate.sh and reaches the VMs only through SSM Run Command (via VPC endpoints) and SSH over IAP." src="architecture-light.svg">
</picture>

Regenerate the diagrams with `python make_diagram.py`.

## Why four tunnels

GCP's HA VPN gateway always has **two public IPs** (interfaces 0 and 1).
An AWS VPN connection always has **two tunnels**, both to one customer
gateway IP. Covering both GCP interfaces therefore takes two AWS VPN
connections, and four tunnels:

| AWS VPN connection | Customer gateway | Tunnels | GCP interface |
|---|---|---|---|
| 1 | GCP interface 0's IP | 1 and 2 | 0 |
| 2 | GCP interface 1's IP | 3 and 4 | 1 |

This is Google's documented layout for AWS, and the one that carries HA
VPN's **99.99% availability SLA**: every GCP interface and every AWS tunnel
endpoint has a tunnel, each with its own BGP session, so losing any one of
them leaves traffic flowing on the rest. GCP's external VPN gateway for AWS
is `FOUR_IPS_REDUNDANCY`.

## How the two sides find each other

Each side needs something the other one creates, and Terraform works out
the order from the references:

1. **GCP HA VPN gateway.** Created in seconds, with its two public IPs.
2. **AWS customer gateways → GCP interfaces 0 and 1**, with the Cloud
   Router's ASN, 64514. AWS then creates a **site-to-site VPN connection**
   for each: two tunnels per connection, each with an AWS outside IP, a
   pre-shared key and a /30 of inside addresses for BGP.
3. **GCP external VPN gateway → AWS's four tunnel outside IPs.** GCP's name for
   "the device at the other end".
4. **GCP tunnels, Cloud Router interfaces and BGP peers.** One of each per
   AWS tunnel, using AWS's pre-shared key and inside addresses.

Every tunnel's inside range is fixed in Terraform, so the BGP addresses
are the same on every build. AWS takes the first address of each /30,
the Cloud Router the second:

| Tunnel | Inside range | AWS BGP | GCP BGP |
|---|---|---|---|
| 1 | 169.254.10.0/30 | .1 | .2 |
| 2 | 169.254.10.4/30 | .5 | .6 |
| 3 | 169.254.10.8/30 | .9 | .10 |
| 4 | 169.254.10.12/30 | .13 | .14 |

AWS pins one proposal that GCP accepts, so both ends agree on the first
try: **IKEv2, AES-256, SHA-256, DH group 14** for both phases. AWS's
`startup_action = "start"` makes it dial as well as answer.

**Why BGP, not static routes.** GCP's HA VPN only does dynamic routing
(static routing is only on Classic VPN, which is being phased out). So
each tunnel carries a BGP session. The Cloud Router advertises its subnets
(172.16.1.0/24); AWS's virtual private gateway advertises the VPC
(10.0.0.0/16). Neither side has a static route to the other.

## Validate

`validate.sh` checks each tunnel and BGP session on both sides, what each
side learned over BGP, and sends traffic both ways by private IP, from
inside each VM. Real output:

```
============================================================
AWS <-> GCP Site-to-Site VPN Lab - Validation Output
============================================================

NOTE: AWS:   10.0.0.0/16    VM 10.0.1.14
NOTE: GCP:   172.16.0.0/16  VM 172.16.1.2
NOTE: 4 tunnels, BGP on each.

Check                    Result
-----                    ------
AWS tunnel 1             UP                                   PASS
AWS tunnel 2             UP                                   PASS
AWS tunnel 3             UP                                   PASS
AWS tunnel 4             UP                                   PASS
GCP tunnel 1             ESTABLISHED                          PASS
GCP tunnel 2             ESTABLISHED                          PASS
GCP tunnel 3             ESTABLISHED                          PASS
GCP tunnel 4             ESTABLISHED                          PASS
GCP BGP peer 1           UP                                   PASS
GCP BGP peer 2           UP                                   PASS
GCP BGP peer 3           UP                                   PASS
GCP BGP peer 4           UP                                   PASS
AWS learned via BGP      172.16.1.0/24                        PASS
GCP learned via BGP      10.0.0.0/16                          PASS
AWS -> GCP ping          3/3 replies, 4.909 ms                PASS
AWS -> GCP HTTP          Hello from GCP                       PASS
GCP -> AWS ping          3/3 replies, 5.004 ms                PASS
GCP -> AWS HTTP          Hello from AWS                       PASS

NOTE: All 18 checks passed.
```

* **Tunnels** come from each cloud's own view: AWS's tunnel telemetry
  (`UP` / `DOWN`, which on a BGP connection means BGP is up too) and GCP's
  tunnel status (`ESTABLISHED`).
* **BGP** is the Cloud Router's status for each peer, and the routes each
  side learned: AWS's route table shows 172.16.1.0/24 from the virtual
  private gateway, the Cloud Router's best routes show 10.0.0.0/16.
* **HTTP** is a `curl` to the other VM's private IP, which must answer
  `Hello from` the other cloud.
* **Ping** is about 5 ms: us-east-1 and us-east4 are both in northern
  Virginia.

## Curl across the tunnel

```bash
./aws.sh    # on the AWS VM: curl http://<GCP VM IP>/   ->  Hello from GCP
./gcp.sh    # on the GCP VM: curl http://<AWS VM IP>/   ->  Hello from AWS
```

Each prints both VMs' private IPs, runs one `curl` on its VM across the
VPN, and shows the answer:

```
NOTE: AWS EC2 instance is 10.0.1.14.
NOTE: GCP VM instance is 172.16.1.2.
NOTE: On the AWS EC2 instance: curl http://172.16.1.2/

Hello from GCP
```

`aws.sh` runs it with SSM Run Command, `gcp.sh` with SSH over IAP:
neither VM has a public IP.

## Prerequisites

* [Terraform](https://developer.hashicorp.com/terraform/install) 1.5 or
  newer.
* The [AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html),
  logged in to an account that can create VPCs, VPNs, EC2 and IAM roles.
  `aws sts get-caller-identity` must work. The region is us-east-1
  (`aws_region` in `01-vpn/main.tf`).
* The [gcloud CLI](https://cloud.google.com/sdk/docs/install) and a
  service account key with Compute Admin and IAP-secured Tunnel User (or
  Owner) on the project, saved as `credentials.json` in the repository
  root. It is gitignored. `check_env.sh` logs in with it and enables the
  Compute Engine and IAP APIs, and Terraform reads the same file. The
  region is us-east4 (`gcp_region`).
* `jq`.

## Download

```bash
git clone https://github.com/mamonaco1973/aws-gcp-vpn-lab.git
cd aws-gcp-vpn-lab
```

## Deploy

```bash
./apply.sh
```

`apply.sh` runs `check_env.sh`, builds everything with Terraform, waits for
both VMs to serve their pages and for every tunnel and BGP session to come
up on both sides, then runs `validate.sh`.

**It takes about 15 minutes, and AWS is most of it.** The two AWS VPN
connections build in parallel (5 to 11 minutes in testing), then AWS's
tunnel status takes a few more minutes to report all four tunnels UP.
Everything on GCP is up in under a minute.

## Teardown

```bash
./destroy.sh
```

Terraform removes everything on both clouds, then the script checks that
nothing named `aws-gcp-vpn` is left: VPC, instance, VPN connections,
customer gateways and virtual private gateway on AWS; instance, tunnels,
gateways, router and network on GCP.

## Cost

About **$0.36 an hour** while it is up, roughly $8.60 a day: list prices,
December 2026.

| Item | Per hour |
|---|---|
| GCP HA VPN tunnels, 4 × $0.05 | $0.20 |
| AWS site-to-site VPN connections, 2 × $0.05 | $0.10 |
| AWS VPC interface endpoints, 3 | ~$0.03 |
| Two small VMs (t3.micro, e2-small) | ~$0.03 |

Data across the tunnels is billed as internet egress on both clouds, which
is pennies for this lab. Destroy it when you are done.

## Files

| File | What it does |
|---|---|
| `check_env.sh` | Checks the tools, the AWS login and the GCP service account; enables the APIs |
| `apply.sh` | Builds the lab, waits for the VMs, tunnels and BGP, runs `validate.sh` |
| `validate.sh` | Tunnels and BGP on both sides, learned routes, ping and HTTP both ways |
| `destroy.sh` | Tears it all down and checks for leftovers |
| `aws.sh` | From the AWS VM, curl the GCP VM |
| `gcp.sh` | From the GCP VM, curl the AWS VM |
| `lab-common.sh` | Runs commands on the VMs with SSM and SSH over IAP |
| `01-vpn/main.tf` | Providers and variables (regions, address spaces, ASNs, sizes) |
| `01-vpn/aws.tf` | VPC, subnet, SSM endpoints, VM |
| `01-vpn/gcp.tf` | VPC, subnet, firewall rules, SSH key, VM |
| `01-vpn/vpn.tf` | Both sides of the VPN: HA VPN gateway, Cloud Router, virtual private gateway, customer gateways, VPN connections, external VPN gateway, tunnels and BGP peers |
| `01-vpn/scripts/web.sh.tpl` | Startup script: "Hello from AWS / GCP" on port 80 |
| `make_diagram.py` | Draws `architecture-{light,dark}.svg` |

## Notes from building it

* **No static routes anywhere.** Each side learned the other's address
  space over BGP; AWS's route table shows 172.16.1.0/24 with origin
  `EnableVgwRoutePropagation`.
* **The AWS VPN connections are the long pole**, 5 to 11 minutes to
  `available` in testing. The GCP HA VPN gateway took 11 seconds and the
  Cloud Router 22.
* **AWS reports a tunnel UP only once BGP is up over it.** With static
  routing, UP means IPsec is up; with BGP, both.
* **GCP is ready before AWS says so.** In the recorded build, GCP showed
  all four tunnels ESTABLISHED and all four BGP sessions UP at once, while
  AWS's telemetry took about four more minutes to report the last of its
  four tunnels UP.
* **gcloud's IAP SSH can fail transiently.** One `gcp.sh` run got
  "Authentication backend unavailable" from gcloud; the rerun a minute
  later worked.
* **IAP needs only a firewall rule.** SSH from IAP's range,
  35.235.240.0/20, on port 22. The key is generated by Terraform and put in
  the VM's own metadata, so nothing is added to the project's metadata or
  to OS Login.
