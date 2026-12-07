#!/bin/bash
# EC2 user data for storefront-template (Amazon Linux 2023, x86_64, t3.micro)
# Installs Apache, reads this instance's identity document via IMDSv2 and
# publishes it inside the storefront page, so every response shows WHICH
# server (instanceId / availabilityZone) handled the request.

dnf install -y httpd-2.4.71-1.amzn2023.0.1

# IMDSv2: a session token is required to read instance metadata
TOKEN=$(curl -X PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")

IDENTITY_DOCUMENT=$(curl \
  -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/dynamic/instance-identity/document)

cat > /var/www/html/index.html <<EOF
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Sale-Ready Storefront</title>
  <style>
    :root {
      color-scheme: dark;
      font-family: Segoe UI, Arial, sans-serif;
    }
    body {
      margin: 0;
      min-height: 100vh;
      display: grid;
      place-items: center;
      background: linear-gradient(135deg, #07162e, #123f68);
      color: #f5f8ff;
    }
    .card {
      width: min(760px, 88vw);
      padding: 2rem;
      border: 1px solid #4f8cc9;
      border-radius: 18px;
      background: rgba(5, 18, 37, 0.9);
      box-shadow: 0 18px 50px rgba(0, 0, 0, 0.35);
    }
    .status {
      display: inline-block;
      padding: 0.35rem 0.7rem;
      border-radius: 999px;
      background: #0f7b4d;
      font-weight: 700;
    }
    pre {
      overflow-x: auto;
      padding: 1rem;
      border-radius: 10px;
      background: #020913;
      color: #9fe2bf;
    }
  </style>
</head>
<body>
  <main class="card">
    <span class="status">Storefront online</span>
    <h1>Flash Sale Ready</h1>
    <p>This private EC2 server received your request through the Application Load Balancer.</p>
    <h2>Responding instance</h2>
    <pre>${IDENTITY_DOCUMENT}</pre>
  </main>
</body>
</html>
EOF

systemctl start httpd
systemctl enable httpd
