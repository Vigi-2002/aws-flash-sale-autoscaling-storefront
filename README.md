# Sale-Proof Storefront on AWS

**A highly available, self-healing, auto-scaling web storefront: a public Application Load Balancer in front of private EC2 instances across two Availability Zones, with both scheduled and request-driven scaling.**

![AWS](https://img.shields.io/badge/AWS-VPC%20%7C%20EC2%20%7C%20ALB%20%7C%20Auto%20Scaling-FF9900?logo=amazonaws&logoColor=white)
![Region](https://img.shields.io/badge/Region-ap--south--1%20(Mumbai)-232F3E)
![PowerShell](https://img.shields.io/badge/Testing-PowerShell-5391FE?logo=powershell&logoColor=white)

![Live storefront served from a private EC2 instance](docs/screenshots/07-storefront-live.png)

*The live storefront. Each response prints the identity of the server that handled it, so load balancing, failover and scaling can be seen directly.*

---

## Why this project

I wanted to solve a specific, realistic problem: a flash sale can send a rush of shoppers to an online store at once, and a single server turns that rush into slow pages or a complete outage. I wrote that problem statement myself and built an environment that:

1. keeps serving traffic when a server dies,
2. grows ahead of a planned sale and shrinks afterwards, and
3. reacts on its own to unexpected traffic spikes,

while keeping the servers private and keeping cloud spend under control.

## Results at a glance

| Scenario | What I did | Result |
|---|---|---|
| **Load balancing across AZs** | Sent 12 requests to the public endpoint | Responses came from different instances in both `ap-south-1a` and `ap-south-1b` |
| **Server failure** | Terminated one of two instances while sending requests | The storefront kept responding from the surviving server; Auto Scaling launched a replacement automatically |
| **Planned sale window** | Scheduled actions `sale-start` and `sale-end` | Fleet grew from **2 to 4** at 22:32 IST and returned to **2** at 22:40 IST; all four servers answered requests at peak |
| **Unplanned traffic spike** | Fired 1,200 requests with a PowerShell load test | Request count per target peaked at **~255**; the CloudWatch alarm fired and the group scaled **2 to 4 about 12 seconds later**, then scaled back in once traffic stopped |

## Architecture

```mermaid
flowchart TB
    user([Customer / Browser]) -->|HTTP :80| alb["Application Load Balancer<br/>storefront-alb (internet-facing)"]

    subgraph VPC["sale-ready-vpc · 10.0.0.0/16 · ap-south-1"]
        subgraph AZa["Availability Zone ap-south-1a"]
            pubA["Public subnet<br/>ALB node + NAT Gateway"]
            privA["Private subnet<br/>EC2 + Apache"]
        end
        subgraph AZb["Availability Zone ap-south-1b"]
            pubB["Public subnet<br/>ALB node + NAT Gateway"]
            privB["Private subnet<br/>EC2 + Apache"]
        end
    end

    alb --> privA
    alb --> privB
    asg["Auto Scaling group storefront-asg<br/>min 2 · max 4"] -. launches / replaces .-> privA
    asg -. launches / replaces .-> privB
    privA -. outbound via NAT .-> pubA
    privB -. outbound via NAT .-> pubB
    pubA --> igw[(Internet Gateway)]
    pubB --> igw
    cw["CloudWatch alarms"] -. request count per target .-> asg
    sched["Scheduled actions<br/>sale-start / sale-end"] -.-> asg
```

### Key design decisions

- **Two Availability Zones everywhere**: subnets, NAT Gateways, ALB nodes and instances, so losing one zone does not take the store down.
- **Private compute**: instances have no public IP and no key pair. The only way in is through the load balancer.
- **Security group chaining**: `storefront-server-sg` accepts HTTP *only* from `storefront-alb-sg`, not from the internet.
- **IMDSv2 required**: instance metadata needs a session token, which blocks the simple SSRF-style metadata lookups that IMDSv1 allows.
- **ELB health checks on the Auto Scaling group**: a server is replaced when the *application* stops answering, not only when the VM dies.
- **One NAT Gateway per AZ**: private instances keep outbound access even if one zone fails (at the cost of an extra NAT Gateway).
- **Two scaling strategies**: scheduled scaling for predictable demand, target tracking for unpredictable demand.
- **Cost guardrail created first**: an AWS Budget with an alert before any billable resource exists.

## Tech stack

| Area | Services / tools |
|---|---|
| Networking | Amazon VPC, public and private subnets, Internet Gateway, NAT Gateways, route tables, S3 gateway endpoint |
| Compute | Amazon EC2 (Amazon Linux 2023, `t3.micro`), launch templates, user data, IMDSv2 |
| Traffic | Application Load Balancer, target groups, health checks |
| Resilience and scaling | EC2 Auto Scaling, scheduled actions, target tracking policy |
| Observability | Amazon CloudWatch alarms and metrics, Auto Scaling activity history |
| Cost control | AWS Budgets |
| Testing | Windows PowerShell (`Invoke-WebRequest`) |

---

## Build walkthrough

### 1. Cost guardrail

Before creating anything billable, I set up `storefront-cost-budget`: a $10 monthly cost budget with an alert when actual cost passes $5. A budget only warns; it does not stop resources, so a cleanup plan is still needed (see [Cost and cleanup](#cost-and-cleanup)).

![AWS Budgets showing storefront-cost-budget](docs/screenshots/01-cost-budget.png)

*The forecast column already projects spend above the $10 budget, a reminder that NAT Gateways and load balancers bill by the hour.*

### 2. Network: `sale-ready-vpc`

A VPC (`10.0.0.0/16`) across two AZs with two public and two private subnets, an Internet Gateway, one NAT Gateway per AZ and an S3 gateway endpoint.

![VPC resource map](docs/screenshots/02-vpc-resource-map.png)

### 3. Security boundaries

Two security groups: the ALB group accepts HTTP from anywhere, and the server group accepts HTTP only from the ALB group.

![storefront-server-sg inbound rule referencing the ALB security group](docs/screenshots/03-server-sg-inbound-rule.png)

### 4. Launch template

`storefront-template` defines the server recipe: Amazon Linux 2023, `t3.micro`, `storefront-server-sg`, no public IP, IMDSv2 required. The [user-data script](scripts/user-data.sh) installs Apache and writes the instance's identity document into the page.

![Launch template details](docs/screenshots/04-launch-template.png)

### 5. Application Load Balancer and target group

`storefront-alb` is internet-facing and spans both public subnets, forwarding HTTP:80 to the `storefront-targets` target group. Following the guide, I created the target group **empty** first, so the public path could be tested before any compute existed (an empty target group makes the ALB answer HTTP 503), then added the servers through Auto Scaling.

![ALB details: active, internet-facing, two AZs](docs/screenshots/05-alb-details.png)

Once the Auto Scaling group registered its instances, both targets turned healthy, one per AZ:

![Target group with two healthy targets across two AZs](docs/screenshots/06-target-group-healthy.png)

### 6. Proving load balancing

I used a PowerShell loop ([`scripts/Test-Storefront.ps1`](scripts/Test-Storefront.ps1)) to send repeated requests and read the `instanceId` and `availabilityZone` from each response.

| Run | Moment | Servers that answered |
|---|---|---|
| 1 | Baseline, 2 servers | `i-022574a8…` (1b) and `i-09e1d417…` (1a) |
| 2 | Just after terminating `i-022574a8…` | Only `i-09e1d417…` (1a); all 12 requests still returned the storefront |
| 3 | After recovery | `i-09e1d417…` (1a) and the replacement `i-0cc77ee1…` (1b) |
| 4 | Sale window, 4 servers | `i-0ef643db…` (1a), `i-0b3dd59a…` (1b), `i-09e1d417…` (1a), `i-0cc77ee1…` (1b) |

### 7. Self-healing: terminate a server on purpose

I raised the group to min/desired 2, then terminated one instance while sending requests. The ALB routed everything to the healthy server, and Auto Scaling detected the failed instance and launched a replacement in the same AZ.

![Auto Scaling activity: instance terminated, replacement launched](docs/screenshots/08-self-healing-activity.png)

The full activity history shows the whole story so far: first launch, scale to 2, failure and replacement, then the scheduled sale-start launches:

![Auto Scaling activity history](docs/screenshots/09-asg-activity-history.png)

### 8. Planned scaling: the sale window

Two one-time scheduled actions modelled a sale:

| Time (IST, 4 Dec 2026) | Action | Capacity |
|---|---|---|
| 22:32 | `sale-start` | desired **2 → 4** |
| 22:40 | `sale-end` | desired **4 → 2** (min 2, max 4) |

New instances were launched about 10 seconds after `sale-start` fired. After `sale-end`, Auto Scaling terminated the two oldest instances and the group settled back at its two-server baseline.

![sale-end scale-down in activity history](docs/screenshots/10-sale-end-scale-down.png)

![Two InService instances after the sale, one per AZ](docs/screenshots/11-instances-after-sale.png)

### 9. Secret mission: reacting to unexpected traffic

Scheduled scaling cannot predict a surprise. I added a **target tracking policy**, `surprise-traffic`, that keeps *Application Load Balancer request count per target* near **10**, with a 60-second instance warm-up and scale-in enabled.

![surprise-traffic target tracking policy](docs/screenshots/12-surprise-traffic-policy.png)

Then I generated load with [`scripts/load-test.ps1`](scripts/load-test.ps1) (1,200 sequential requests from one machine):

![load-test.ps1](docs/screenshots/13-load-test-script.png)

The `RequestCountPerTarget` metric jumped to roughly **255**, far above the threshold. The high alarm (`> 10` for 3 datapoints within 3 minutes) fired:

![AlarmHigh graph showing the traffic spike](docs/screenshots/14-alarm-high-graph.png)

The policy responded within seconds, taking the group from 2 to 4 instances:

![Auto Scaling activity: surprise-traffic scales out from 2 to 4](docs/screenshots/17-surprise-traffic-scale-out.png)

Target tracking creates and manages its own CloudWatch alarms. After the spike, `AlarmHigh` returned to **OK** while `AlarmLow` (`< 7` for 15 datapoints within 15 minutes) went into **alarm**, which drives scale-in:

![The two target tracking alarms and their states](docs/screenshots/15-alarm-states.png)

![AlarmLow graph](docs/screenshots/16-alarm-low-graph.png)

With traffic gone, the fleet settled back to its two-server baseline:

![Final state: two running instances, one per AZ](docs/screenshots/18-final-instances.png)

---

## Troubleshooting log

Things that went wrong and how I fixed them. This was the most useful part of the project.

| Problem | Cause | Fix | Lesson |
|---|---|---|---|
| VPC creation failed with an Elastic IP limit error | The per-Region quota (default 5 Elastic IPs) was reached, most likely by addresses left over from earlier attempts: deleting a NAT Gateway does **not** release its Elastic IP | Built the lab in **Mumbai (`ap-south-1`)** instead of N. Virginia, since quotas are per Region (also lower latency from India) | Always release Elastic IPs during cleanup; check quotas early |
| Endpoint would not load in the browser | The ALB only has an **HTTP:80** listener, and Edge was trying `https://`. A brand-new ALB's DNS name can also take a couple of minutes to resolve | Typed the URL explicitly as `http://…` | Know which listeners exist; HTTPS needs a certificate and a 443 listener |
| Target group showed 0 targets right after creating the Auto Scaling group | Instance was still launching and bootstrapping | Waited for the instance to reach InService, then the target went Initial → Healthy | Bootstrap time matters; health checks only pass once Apache is up |
| New targets showed *Unhealthy* for a few minutes during scale-out | User-data installs Apache after boot, so early health checks fail | Waited for the install to finish | Pre-baked AMIs or warm pools would remove this delay |
| Scheduled action time zone confusion | The console offered `Indian/Christmas` (GMT+7), not India; `Asia/Kolkata` was not listed | Switched to UTC and used the form's own "current time" as the reference | Always sanity-check the clock the form shows |

The browser error from the "endpoint would not load" problem:

![Browser unable to reach the ALB endpoint](docs/screenshots/19-endpoint-unreachable.png)

## Cost and cleanup

The two NAT Gateways and the ALB are the main hourly charges, and they keep billing until deleted. Teardown order matters because of dependencies:

- [ ] Delete scheduled actions (`sale-start`, `sale-end`) and the `surprise-traffic` policy
- [ ] Delete `storefront-asg` and wait for instances to terminate
- [ ] Delete `storefront-template`
- [ ] Delete `storefront-alb`, then `storefront-targets`
- [ ] Delete any leftover project EBS volumes
- [ ] Delete both NAT Gateways, then **release both Elastic IPs**
- [ ] Delete `sale-ready-vpc` (removes subnets, route tables, Internet Gateway, security groups)
- [ ] Delete `storefront-cost-budget`

## What I would improve next

- **HTTPS**: ACM certificate, a 443 listener and an HTTP-to-HTTPS redirect.
- **Infrastructure as Code**: rebuild this stack with Terraform or CloudFormation so it can be created and destroyed in one command (this also removes the manual cleanup risk).
- **Faster, safer instance startup**: bake a custom AMI instead of installing a pinned Apache version at boot (pinned package versions can disappear from repositories over time).
- **Lower cost for non-production**: one NAT Gateway, or VPC endpoints, instead of one NAT Gateway per AZ.
- **Alerting**: CloudWatch alarms for unhealthy hosts and 5xx rates, notifying through SNS.
- **Edge protection**: AWS WAF on the ALB; Session Manager instead of any SSH path for administration.
- **Smarter scaling**: combine request count with target response time, and try predictive scaling for recurring sales.

## Repository structure

```
.
├── README.md
├── scripts/
│   ├── user-data.sh          # EC2 bootstrap: installs Apache, shows instance identity
│   ├── Test-Storefront.ps1   # request loop: which instance / AZ answered each request
│   └── load-test.ps1         # load generator for the target tracking test
└── docs/
    └── screenshots/          # evidence for each stage (account IDs and usernames redacted)
```

## Run it yourself

1. Follow the guided project NextWork drafted for this brief: [Build a Sale-Proof EC2 Storefront](https://nextwork.ai/projects/bd7e8c8d-364c-4fc0-859f-3f33f35204a8).
2. Use [`scripts/user-data.sh`](scripts/user-data.sh) as the launch template user data (paste it as plain text; do not tick the base64 box).
3. Test with `.\scripts\Test-Storefront.ps1 -Endpoint <your-alb-dns-name>`.
4. Run the load test with `powershell -ExecutionPolicy Bypass -File .\scripts\load-test.ps1 -Endpoint <your-alb-dns-name>`.
5. **Clean up when finished** to avoid ongoing charges.

## Credits

I defined the problem statement (a storefront that stays up through a flash sale) and had [NextWork](https://nextwork.ai) draft a custom guided project around it. NextWork drafted the step-by-step build plan and the bootstrap script. I built the environment myself in AWS, chose to run it in Mumbai, debugged the issues in the [troubleshooting log](#troubleshooting-log), wrote the testing scripts, captured the evidence and wrote this documentation.

---

**Author:** *Your Name* · [LinkedIn](https://www.linkedin.com/) · [Email](mailto:you@example.com)
