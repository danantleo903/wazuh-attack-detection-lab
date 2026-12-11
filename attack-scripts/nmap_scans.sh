#!/bin/bash
# Usage: ./nmap_scans.sh <target-ip>
TARGET=$1
if [ -z "$TARGET" ]; then
  echo "Usage: $0 <target-ip>"
  exit 1
fi

echo "[*] Full-port SYN scan..."
nmap -sS -p- -T4 "$TARGET"

echo "[*] Service/version + OS fingerprint scan..."
nmap -sV -A "$TARGET"
