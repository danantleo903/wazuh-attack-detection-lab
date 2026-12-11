# Detecting Network Attacks with Wazuh: A Home SOC Lab

Daniel Leon - Independent Practice

*A hands on detection engineering project - a Windows 11 endpoint monitored by Wazuh, attacked from Kali Linux, with custom detections and automated responses.*

---

## *Summary*

* This project simulates a downscaled version of a company's security team: 
	* Machine 1: Ubuntu VM running Wazuh, an open source SIEM. 
		* Plays the role of the defender
		* Deployed an agent to watch the Windows 11 machine 
	* Machine 2: Kali Linux machine = access to a wide variety of pentesting tools 
		* Plays the role of the attacker
	* Machine 3: Intentionally vulnerable Windows 11 machine 
		* Plays the role of a normal employee's Windows computer. 

***Two*** realistic attack techniques were simulated and successfully detected:

| Technique              | Description                                                                                                       | MITRE ATT&CK ID |
| ---------------------- | ----------------------------------------------------------------------------------------------------------------- | --------------- |
| Network Reconnaissance | An attacker systematically checks which doors (network ports) are unlocked on a target machine before breaking in | **T1046**       |
| Password Brute Forcing | An attacker rapidly guesses passwords against a real account until one works.                                     | **T1110.001**   |

* [MITRE ATT&CK](https://attack.mitre.org/) : industry standard catalog of attacher behaviors that security teams commonly come across. I mapped my detections to MITRE ATT&CK 

* The lab ALSO builds **automated response** (blocking an attacker's IP address the moment it's caught) and a **tuning process** that measures and reduces false alarms

---

## *Architecture*

Three virtual machines, run locally on a Mac via UTM (Apple's Native Virtualization App): 
* All share ONE private network 

```mermaid
flowchart LR
    subgraph Attacker
        K[Kali Linux<br/>Nmap + Hydra]
    end
    subgraph Target["Monitored Endpoint"]
        W[Windows 11<br/>Wazuh Agent]
    end
    subgraph SOC["Management Plane"]
        U[Ubuntu<br/>Wazuh Manager + Indexer + Dashboard]
    end
    A[Analyst<br/>Mac Browser]

    K -- "attack traffic<br/>(Nmap, Hydra)" --> W
    W -- "log telemetry<br/>(port 1514)" --> U
    U -- "block command<br/>(active response)" --> W
    A -- "HTTPS dashboard<br/>(port 443)" --> U
```

| VM                | Role                                  | Why                                                                                                      |
| ----------------- | ------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| **Kali Linux**    | Attacker                              | Dedicated attack platform; has no Wazuh presence at all, kept fully separate from the monitored systems. |
| **Windows 11**    | Monitored endpoint and attack target  | Represents a typical employee workstation; runs a Wazuh agent that forwards its own logs for analysis.   |
| **Ubuntu Server** | Wazuh manager, indexer, and dashboard | Centralizes all detection on a system separate from the endpoints being attacked.                        |

### Tools: 
* ***Wazuh*** --> an open-source SIEM/XDR platform 
	* Chosen over Splunk because every Waazuh component has a native Apple Silicon (ARM64) build while Splunk Enterprise has inconsistent support for ARM64, forcing SLOWWWW emulation
* ***Nmap*** --> industry standard network scanner
* ***Hydra*** --> credential brute-forcing tool
	* Used to generate realistic attacker traffic for analysis 

---

## *How a Detection Happens*

```mermaid
flowchart TD
    A["Raw event occurs<br/>(blocked connection, failed login)"] --> B["Windows writes it to a log<br/>(Firewall log / Security event log)"]
    B --> C["Wazuh agent forwards the log line"]
    C --> D["Manager DECODES it<br/>(extracts fields: IP, port, user)"]
    D --> E["Manager matches RULES<br/>(does this field pattern matter?)"]
    E --> F["Correlation rule COUNTS repeats<br/>(15+ in 60s = scan, 5+ in 120s = brute force)"]
    F --> G["Alert generated + tagged with MITRE ID"]
    G --> H["Active response triggers<br/>(attacker IP auto-blocked)"]
```

* Neither Nmap or Hydra are recognized by name in any rule 
* It is the **behavior** that gets detected:
	* Unusually high rate of blocked connections 
	* Unusually high rate of failed logins from one source
* Real detection works similarly, since attacker tools constantly change, but the **behaviors** produced often persist

---

## MITRE ATT&CK Mapping

| Technique | Sub-technique | Tool | Data Source | Detection Logic |
| --- | --- | --- | --- | --- |
| **T1046** – Network Service Discovery | — | Nmap | Windows Firewall drop log (`pfirewall.log`), via a custom decoder | 10+ blocked connections from one source IP within 60 seconds (tuned down from an initial 15) |
| **T1110** – Brute Force | T1110.001 – Password Guessing | Hydra (SMB2) | Windows Security event log (Event ID tied to logon failure), via Wazuh's built-in Windows ruleset | 3+ failed logons from one source IP within 120 seconds (tuned down from an initial 5) |

---

## Phase 0 — Environment & Networking

All three VMs were placed on UTM's **Shared Network** mode, giving them a common private subnet with outbound internet access (needed for software installation). Each VM's IP address was recorded and cross-checked with `ping` for mutual reachability.

On the Ubuntu VM, three firewall ports were explicitly opened to support Wazuh's manager-facing traffic:

```bash
sudo ufw allow 443/tcp    # Wazuh dashboard (HTTPS)
sudo ufw allow 1514/tcp   # Agent-to-manager event traffic
sudo ufw allow 1515/tcp   # Agent enrollment
```

---

## *Phase 1 — Wazuh Manager Installation (Ubuntu)*

Wazuh is three components working together, all installed on one Ubuntu host in an "all-in-one" configuration: 

- **Wazuh indexer** — stores and indexes all incoming security data (built on OpenSearch).
- **Wazuh manager** — receives agent telemetry, applies decoders and rules, generates alerts.
- **Wazuh dashboard** — the web interface used to search data, view alerts, and manage agents.

```bash
curl -sO https://packages.wazuh.com/4.14/wazuh-install.sh
sudo bash ./wazuh-install.sh -a
```

Admin credentials were retrieved from the generated archive, and the dashboard confirmed reachable at `https://<ubuntu-ip>`.

---

## *Phase 2 — Windows 11 Target Prep*

A default Windows 11 install blocks nearly all inbound connections and logs none of what it blocks. This phase deliberately opened a narrow, controlled attack surface and made sure the resulting activity would leave an evidence trail.

A disposable, low privilege test account, `Sevro`, was created, since standard (non admin) users are often primary targets for attackers

```powershell
net user Sevro "Winter2024!" /add
```

SMB file sharing was enabled (port 445) because SMB's authentication process is what Hydra's brute force module dirves, through a hidden admin connection point (IPC$)

```powershell
Set-NetFirewallRule -DisplayGroup "File and Printer Sharing" -Enabled True
```

I turned off Windows Firewall's drop logging, since Windows silently drops unsolicited connections by default without recording any of it. Without this, the Nmap scan would leave no trace: 

```powershell
Set-NetFirewallProfile -All -LogBlocked True -LogFileName "%systemroot%\System32\LogFiles\Firewall\pfirewall.log" -LogMaxSizeKilobytes 16384
```

---

## *Phase 3 — Wazuh Agent Deployment*

The agent was installed via the dashboard's deployment wizard, which generates an installation command pre-filled with the correct package URL and manager address. After installation, the service was started and confirmed **Active** in the dashboard view.

```powershell
Get-Service -Name "*wazuh*" | Restart-Service
```

By default, the agent monitors Windows' built-in **Security, Application, and System** channels: 
* Logon events (including failures) were forwarded with no extra configuration
* I manually added the firewall drop log source from Phase 2 with a `<localfile>` entry in the agent's config file

---

## *Phase 4 — Attack Simulation*

Execution of attacker behavior from Kali against the prepared Windows target

### **Reconnaissance (T1046):**

```bash
nmap -sS -p- -T4 <192.168.64.5>
nmap -sV -A <192.168.64.5>
```

1. A SYN scan (`-sS`) across all 65,535 ports (`-p-`) at an aggressive timing speed (`-T4`) generates the maximum number of logged firewall drops
	* Found seven ports in under 90 seconds, including 445 (SMB), the one we care about 
2. A second scan with service/version and OS fingerprinting (`-sV -A`) produced a second, distinguishable traffic pattern to compare to.
	* fingerprinted the host as Windows 11 24H2 with high confidence

![Terminal output of the full-port SYN scan (nmap -sS -p- -T4) against the Windows target, completing in 88 seconds and finding seven open ports](docs/screenshots/01-nmap-syn-scan.png)

![Terminal output of the service and OS fingerprinting scan (nmap -sV -A), correctly identifying the target as Windows 11 24H2 with 97% confidence](docs/screenshots/02-nmap-sv-a-scan.png)


### **Brute force (T1110.001):**

```bash
hydra -l Sevro -P wordlist.txt -V smb2://<192.168.64.5>
```

* First attempt failed because Hydra's legacy `smb` only speaks to SMB1 protocol, which is disabled by default on Windows 10 and 11. This is why I switched to the newer `smb2`
* Runs using the real password list succeeded immediately, finding `Winter2024!` 
* A separate run used a password list of decoys (`pleaseeeeletmein`, `yippeee` etc) to produce clean and unresolved login telemetry to compare to the successful attempt 

![Terminal output of a successful Hydra run against SMB2, finding the Sevro account's password on the third of four attempts](docs/screenshots/03-hydra-success.png)

![Terminal output of the control run against a five-password decoy list, correctly finding zero valid passwords](docs/screenshots/04-hydra-control-run.png)

**Below Screenshot:** Wazuh dashboard's threat hunting overview, taken immediately after the first Hydra run
* Shows 15 total alerts for the Windows agent
* 5 authentication failures and 5 events initially read as authentication successes


![Wazuh threat-hunting dashboard showing 15 total alerts after the first Hydra run, split into authentication failures and successes](docs/screenshots/05-dashboard-overview-15-alerts.png)

**Below Screenshot:** filtering events specifically to the Kali VM's IP
* **NOTE**: many successful logon detection events turned out to be `ANONYMOUS LOGON`,
	* This is an NTLM session negotiation artifact that Hydra's SMB2 module generates as a normal part of opening each connection, not an actual login.
* One genuine pass the hash success (Rule 92657), proving the brute force worked 

![Wazuh events table widened to seventeen hits, surfacing a genuine 'Successful Remote Logon Detected - User:\\Sevro' event (rule 92657) sitting between the ANONYMOUS LOGON artifacts and the logon failures](docs/screenshots/07-events-17hit-rule92657.png)

---

## *Phase 5 — Writing the Detections*

Wazuh's analysis has ***TWO*** stages: 
1. **Decoding**: turning a raw line of text into structured fields (IP addr, port number, username).
2. **Rule Matching**: checking those fields against conditions ("did this happen 15+ times from the same source in the last minute?")
Wazuh ships thousands of decoders and rules for common formats out of the box, but nothing for the Windows Firewall's plain text log, which I wrote from scratch. 

**A custom decoder** was written to parse `pfirewall.log` DROP lines into named fields (`srcip`, `dstip`, `dstport`, `protocol`). I checked the real log format directly in the Windows VM (below) 

![PowerShell tailing the live pfirewall.log, confirming the exact field order and spacing of real DROP lines](docs/screenshots/08-pfirewall-log-tail.png)

I ran that a raw line through Wazuh's `wazuh-logtest`, which turned up the following:
* Wazuh already ships a built in decoder for this exact format (`windows-firewall`)
* It is the built in Rule 4101, "Firewall drop event" 
The **custom decoder** and **correlation rule** were still built since my goal was MITRE tagged, frequency based scan detection INSTEAD OF Wazuh's generic per event firewall alert 

![wazuh-logtest decoding a real pfirewall.log line via Wazuh's built-in windows-firewall decoder, matching built-in rule 4101 before any custom rule even enters the picture](docs/screenshots/09-wazuh-logtest-builtin-decoder.png)

### **Two Correlation Rules**:

- ***Port scan (T1046):*** 15+ blocked connections from the same source IP within 60 seconds.
- ***Brute force (T1110.001):*** instead of writing a new decoder, this rule was built on top of Wazuh's *existing* Windows Security ruleset
	- A base rule ID for "logon failure" was used as the trigger for a new counting rule, tagged with the MITRE ID.

```xml
<rule id="100100" level="3">
  <decoded_as>win-fw-block-fields</decoded_as>
  <description>Windows Firewall blocked a connection from $(srcip)</description>
  <group>firewall,</group>
</rule>

<rule id="100101" level="10" frequency="15" timeframe="60">
  <if_matched_sid>100100</if_matched_sid>
  <same_source_ip />
  <description>Possible port scan: $(srcip) triggered 15+ blocked connections in 60s</description>
  <mitre><id>T1046</id></mitre>
  <group>recon,attack,</group>
</rule>
```

---

## *Phase 6 — Automated Response*

This phase added automatic blocking of an attacking IP address the MOMENT either custom detection rule fires. 
* Wazuh's active response messages arrive as a JSON object piped into a script's standard input, not as a command line argument
* This means the response script has to parse structured data rather than just read a value, which this Powershell script handles: 

```powershell
$inputJson = [Console]::In.ReadLine()
$data = $inputJson | ConvertFrom-Json
$srcIp = $data.parameters.alert.data.srcip
if ($data.command -eq "add" -and $srcIp) {
    netsh advfirewall firewall add rule name="wazuh-block-$srcIp" dir=in action=block remoteip=$srcIp
}
```

* Wrapped in a small `.cmd` launcher, placed on the **Windows agent** in its `active-response\bin\` folder, and registered on the **Ubuntu manager** via a `<command>` and `<active-response>` block in `ossec.conf` binding it to the two detection rule IDs.
* The script was tested **standalone first**, with a fabricated JSON message piped directly into it, before ever wiring it into the live Wazuh pipeline

**Below Screenshot:** Confirms response script works. 
* PowerShell output of `Get-NetFirewallRule -DisplayName "wazuh-block-*"` after a manual test invocation, 
* Shows a real, correctly named, enabled inbound block rule (`wazuh-block-192.168.64.2`)
	* Proves the script correctly parse then nested JSON structure and made a Windows Firewall CHANGE 

![PowerShell output of Get-NetFirewallRule confirming a real wazuh-block firewall rule was created by the active-response script](docs/screenshots/10-active-response-firewall-rule.png)

---

## *Phase 7 — Dashboard & MITRE Visualization*

**Below Screenshot:** BOTH the detection rules were tagged with `<mitre><id>...</id></mitre>` in Phase 5, meaning Wazuh's **MITRE ATT&CK module** required NO additional configuration to populate:
* It auto aggregates and displays alers by technique noce the rule fires  

![Wazuh's built-in MITRE ATT&CK dashboard, auto-populated purely from rule.mitre.id tags across both agents, with no manual configuration](docs/screenshots/11-mitre-attck-dashboard.png)

**Below Screenshot:** I also built a supplementary custom dashboard: 
* Used Wazuh's dashboard visualization tools to consolidate visuals into one view 
* **Combines**: alerts over time timeline, top attacker IP breakdown, rule severity distribution, MITRE technique count panel 
* Gives a ONE PAGE picture of the lab's detection coverage 
* The *dashboard*, *visualizations*, and underlying *index pattern* were exported as a NDJSON file and can be accessed from *dashboards*

![The custom dashboard, with panels for alerts over time, MITRE technique counts, rule-level distribution, and top attacker IP](docs/screenshots/12-custom-dashboard.png)

---

## *Phase 8 — Threshold Tuning & Real Debugging Saga*

I wanted to measure what "normal" activity looks like in comparison to "attack" activity and draw the line between them. The port scan rule started at 15 blocked connections per 60 seconds, and the brute force rule at 5 failed logins per 120 seconds, which are reasonable starting guesses. 

I spent roughly 15 minutes generating ordinary VM use (logins, mistyped password, idle time), which produced effectively zero events anywhere near either threshold, which confirmed there was real headroom before any false positive would occur.

A deliberately slow scan (`nmap -sS -p- -T1`) tested the detection's actual limits. Spread thinly enough over time, this scan fell below the 60 second counting window and evaded the specific rule. 

To fix this, I appended an `<ignore>120</ignore>` tag onto both correlation rules so that a single long running attack produces ONE single alert instead of firing off every time the threshold condition is met. This is meant to replicate alert throttling in Wazuh, a feature present in commercial SIEM platforms (like Splunk).

Both thresholds were tightened:
* Port scan rule moved from 15 blocked connections per 60s to 10 
* Brute force rule from 5 failed logins per 120s to 3 

![The final local\_rules.xml, showing both correlation rules at their tuned thresholds: frequency 10/60 for the port-scan rule and frequency 3/120 for the brute-force rule](docs/screenshots/13-local-rules-final-tuned.png)

---

## *Lessons Learned*

- Old protocols can break tools in ways that take real time to diagnose. Hydra's SMB1 only module failed against Windows 11 simply because Windows switched SMB1 off by default years ago.
- One bad line of config can take the whole system down. A single typo in a correlation rule crashed the entire Wazuh manager, which is why a config check now runs before every restart. 
- A dashboard count isn't proof of what happened. "5 successful logins" looked harmless, but one of them was an actual compromise. 
- Good detections watch behavior, not tool names. Nothing in this lab checks for "Nmap" or "Hydra" specifically; it flags unusual rates of blocked connections or failed logins instead, which holds up even if the attacker switches tools.
- Deciding something is suspicious and acting on it are two separate jobs. Wazuh splits these between the manager and the agent. 
- Set a baseline before setting a threshold. A number picked without first measuring normal activity is a guess, not a decision.
- When something that worked yesterday breaks today, check the boring stuff first: a setting, a stale IP, a reboot. Do this BEFORE you start assuming the logic is wrong. 

---

## *Obstacles Encountered (Quick Reference)*

| Obstacle                                                             | Root Cause                                                                          | Fix                                                                                                |
| -------------------------------------------------------------------- | ----------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| Hydra: "invalid reply from target" against SMB                       | Hydra's `smb` module only speaks SMB1, disabled by default on Windows 11            | Switched to Hydra's `smb2` module                                                                  |
| Dashboard showed "5 successful logins" that weren't real compromises | Misread `ANONYMOUS LOGON` NTLM session artifacts as genuine account logins          | Filtered events by source IP and inspected raw `rule.description` fields                           |
| Wazuh manager failed to start after reboot                           | `<if_sid>` used instead of `<if_matched_sid>` in a frequency-based correlation rule | Corrected the tag; validated with `wazuh-analysisd -t` before restarting                           |
| Dashboard reported "API connection down"                             | Downstream symptom of the manager being offline                                     | Resolved automatically once the manager restarted cleanly                                          |
| Fresh Nmap scan produced no alerts after a reboot                    | Windows Firewall log wasn't receiving new writes, despite logging showing "enabled" | Systematic elimination (settings → IP → file permissions) identified and resolved the actual cause |
