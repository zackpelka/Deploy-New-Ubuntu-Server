# Deploy-New-Ubuntu-Server

![Version](https://shields.io)
![Platform](https://shields.io)
![Architecture](https://shields.io)
![Kubernetes](https://shields.io)
![Security](https://shields.io)

A single-source-of-truth **Infrastructure-as-Code (IaC)** provisioning and CIS-aligned security hardening script for fresh **Ubuntu Server** deployments. Designed to establish a standardized, auditable baseline across bare-metal nodes, virtual machines, **Raspberry Pi** clusters, and **Kubernetes** (`kubeadm` / K3s) worker and control-plane hosts.

---

## Table of Contents
- [Quick Start](#quick-start)
- [Runtime Flags](#runtime-flags)
- [Execution Architecture](#execution-architecture)
- [Security & System Controls](#security--system-controls)
- [Post-Deployment Verification](#post-deployment-verification)

---

## Quick Start

Run as `root` (or via `sudo`) on a fresh Ubuntu Server installation:

### 1. Standard Ubuntu Server (Base Hardening & Tooling)

curl -fsSL https://githubusercontent.com | sudo bash

===========================================================

2. Raspberry Pi Ubuntu Server
curl -fsSL https://githubusercontent.com | sudo bash -s -- --rpi

================================================================

3. Kubernetes Node (Worker or Control Plane)
curl -fsSL https://githubusercontent.com | sudo bash -s -- --k8s

====================================================================
4. Raspberry Pi + Kubernetes Node

curl -fsSL https://githubusercontent.com | sudo bash -s -- --rpi --k8s

===================================================================






