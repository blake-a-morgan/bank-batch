# Bank Batch: Customer Master System on z/OS

A mainframe batch system for a small retail bank, written in **Enterprise COBOL** and **JCL** and run on a real **IBM z/OS** system (IBM Z Xplore). It maintains a **VSAM KSDS** customer master file. Each night, a single job stream backs up the master, applies the day's transactions and prints a balance report, and each step runs only if the steps before it succeeded.

The project follows the patterns used in production mainframe shops: shared copybooks, jobs that are safe to rerun, FILE STATUS checking on every I/O, return codes that later job steps act on, generation data groups for backups, cataloged procedures, and a prepared restore job for when the nightly run fails.

---

## Tech stack

| Area | Tools |
|---|---|
| Language | Enterprise COBOL |
| Job control | JCL (IF/THEN/ELSE conditions, cataloged procedures, JCLLIB), IDCAMS, DFSORT, IEFBR14 |
| Data | VSAM KSDS, sequential (QSAM) files, generation data groups (GDG) |
| Platform | IBM z/OS (IBM Z Xplore) |
| Automation | PowerShell scripts driving Zowe CLI (submit, wait, parse return codes, download output, check results) |
| Tooling | VS Code, IBM Z Open Editor, Zowe CLI, Git |

---

## Project status

- [x] **Customer record design:** the `CUSTREC` copybook (200-byte fixed record, COMP-3 money fields)
- [x] **VSAM KSDS definition:** a rerunnable IDCAMS job (`DEFCUST`)
- [x] **Seed input layout and test data:** the `CUSTIN` copybook and `data/CUSTIN.txt`
- [x] **Load program written:** `CUSTLOAD` (sequential load into the KSDS)
- [x] **Compile/link JCL, and run CUSTLOAD on z/OS:** `CUSTCMP` compiles and links `CUSTLOAD` then `CUSTRUN` loads the custin data into the CUSTMAST KSDS. `PRTCUST` dumps the output into a sysprint to verify data was successfully loaded.
- [x] **Daily transaction update:** the `TRANREC` / `REJREC` copybooks, the `CUSTUPD` program (random-access VSAM update with 10 business rules and a reject file), and the `UPDCMP` / `UPDRUN` jobs. Verified against a 23-transaction test plan.
- [x] **Customer balance report:** `RPTSORT`, a single DFSORT step that sorts the KSDS by status and prints a paged report with headings, a control break on status, section totals and a grand total. Totals verified against values worked out by hand.
- [x] **Nightly job stream:** `NIGHTLY` backs up the master to a GDG, clears the old reject file, runs the update and prints the report, with an `IF` condition on every step. The update and report steps are cataloged procedures (`UPDPROC`, `RPTPROC`), and the report layout is in a CNTL member. `RESTORE` puts the master back from the latest backup. Tested on a normal run, a forced update failure and a full restore.
- [x] **Automation with Zowe CLI:** PowerShell scripts that take the place of a job scheduler. `run-nightly.ps1` runs the stream, decides on the return code, saves the report and rejects locally, and ends with an exit code. `test-e2e.ps1` is an automated end-to-end test: it rebuilds the master, runs the whole batch cycle on z/OS and checks the business results.

---

## How it works

```
 1. DEFCUST   IDCAMS DELETE / DEFINE CLUSTER ──────► empty KSDS BANK.CUSTMAST

 2. CUSTCMP   IGYWCL (compile + link-edit)
              BANK.COBOL(CUSTLOAD) ─┐
              BANK.COPYLIB ─────────┴──► BANK.LOADLIB(CUSTLOAD)

 3. CUSTRUN   EXEC PGM=CUSTLOAD  (STEPLIB = BANK.LOADLIB)
              BANK.CUSTIN ──READ──► CUSTLOAD ──WRITE──► BANK.CUSTMAST
              (DD CUSTIN, text)        │               (DD CUSTMAST, KSDS)
                                       ▼
                      SYSOUT: read / written / rejected counts
                      RETURN-CODE: 0 / 4 / 16

 4. PRTCUST   IDCAMS PRINT ... DUMP ──► hex + character dump of every record

 5. UPDCMP    IGYWCL ──► BANK.LOADLIB(CUSTUPD)

 6. UPDRUN    STEP05  IEFBR14: delete yesterday's reject file (if any)
              STEP10  EXEC PGM=CUSTUPD
                                         ┌──READ by key──┐
              BANK.TRANIN ──READ──► CUSTUPD          BANK.CUSTMAST
              (DD TRANIN)              │  └──REWRITE───┘  (DD CUSTMAST, I-O)
                                       │
                        valid ◄────────┴────────► invalid
                    balance/status                 BANK.TRANREJ
                    updated in KSDS                (DD REJOUT: txn + reason code)
                                       ▼
                      SYSOUT: read / applied / rejected counts
                      RETURN-CODE: 0 / 4 / 16

 7. PRTCUST   dump again and compare against the expected results

 8. RPTSORT   EXEC PGM=SORT  (one step, no COBOL)
              BANK.CUSTMAST ──SORT by status, account──► OUTFIL ──► RPTOUT
              (SORTIN, KSDS read directly)                │     (132-column report)
                                     HEADER2:  page headings
                                     BUILD:    one detail line per customer
                                     SECTIONS: break on status → TRAILER3 totals
                                     TRAILER1: grand total
```

### The nightly stream

`DEFCUST` and `CUSTRUN` are one-time setup jobs: a real bank never rebuilds its master every night. The nightly run works on the existing master:

```
 NIGHTLY   JCLLIB ORDER=BANK.PROCLIB

 STEP10  IDCAMS REPRO   BANK.CUSTMAST ──► BANK.CUSTMAST.BKUP(+1)   new GDG generation
    │
    │ IF STEP10.RC = 0
    ▼
 STEP20  IEFBR14        delete last night's BANK.TRANREJ
    │
    │ IF STEP10.RC = 0 & STEP20.RC = 0
    ▼
 STEP30  EXEC UPDPROC   CUSTUPD applies BANK.TRANIN to BANK.CUSTMAST     RC 0 / 4 / 16
    │
    │ IF STEP30.UPDATE.RC <= 4
    ▼
 STEP40  EXEC RPTPROC   DFSORT report, control statements from BANK.CNTL(CUSTRPT)

 If STEP30 ends with RC 16, STEP40 is skipped and the stream stops.
 An operator investigates, then runs RESTORE if needed:

 RESTORE  STEP05  IDCAMS PRINT BKUP(0) COUNT(1)       does the backup exist and can it be read?
             │ IF STEP05.RC = 0
          STEP10  IDCAMS DELETE + DEFINE CUSTMAST     empty cluster
             │ IF STEP10.RC = 0
          STEP20  IDCAMS REPRO BKUP(0) ──► CUSTMAST   master is back to its state before the run
```

---

## Repository layout

```
bank-batch/
├── copybooks/
│   ├── CUSTREC.cpy     Customer master record (KSDS layout)
│   ├── CUSTIN.cpy      Seed input record (text layout)
│   ├── TRANREC.cpy     Daily transaction record (41 bytes)
│   └── REJREC.cpy      Rejected transaction record (86 bytes)
├── cntl/
│   └── CUSTRPT.TXT     DFSORT control statements for the balance report
├── data/
│   ├── CUSTIN.txt      Sample customers (fixed-width, 136 bytes/record)
│   └── TRANIN.txt      Test transactions (fixed-width, 41 bytes/record)
├── docs/
│   └── CUSTPRT-layout.txt  Report design: mock-up, column ruler, expected totals
├── jcl/
│   ├── DEFCUST.JCL     Delete and redefine the customer master KSDS
│   ├── CUSTCMP.JCL     Compile and link-edit CUSTLOAD
│   ├── CUSTRUN.JCL     Run CUSTLOAD to load the KSDS
│   ├── PRTCUST.JCL     Dump the KSDS contents for verification
│   ├── UPDCMP.JCL      Compile and link-edit CUSTUPD
│   ├── UPDRUN.JCL      Run CUSTUPD to apply the day's transactions
│   ├── RPTSORT.JCL     Customer balance report (DFSORT OUTFIL)
│   ├── DEFGDG.JCL      Define the GDG base for the master backups
│   ├── NIGHTLY.JCL     Nightly stream: backup, cleanup, update, report
│   └── RESTORE.JCL     Restore the master from the latest backup
├── proc/
│   ├── UPDPROC.JCL     Cataloged procedure: the CUSTUPD step
│   └── RPTPROC.JCL     Cataloged procedure: the report step
├── scripts/
│   ├── BankJobs.ps1    Submit-BankJob: submit, wait, return the RC as a number
│   ├── run-nightly.ps1 Run NIGHTLY, save the output, exit 0 or 1
│   └── test-e2e.ps1    Automated end-to-end test of the full batch cycle
└── src/
    ├── CUSTLOAD.cbl    Load the KSDS from the seed file
    └── CUSTUPD.cbl     Apply transactions to the KSDS, write rejects
```

Downloaded job output goes to `output/`, which is listed in `.gitignore`: it holds run results, not source.

---

## Components

### `DEFCUST.JCL`: define the customer master

Runs **IDCAMS** to (re)create the KSDS `&SYSUID..BANK.CUSTMAST`.

- **Safe to rerun.** The job deletes the cluster first. If the delete fails only because the file doesn't exist yet (condition code 8), the job resets `MAXCC` to 0, so the first run and every later run both end with `CC 0000`.
- **Cluster attributes**

  | Attribute | Value | Why |
  |---|---|---|
  | `INDEXED` | KSDS | Direct access by account number |
  | `KEYS(12 0)` | 12-byte key at offset 0 | `CUST-ACC-NO` |
  | `RECORDSIZE(200 200)` | Fixed 200 bytes | Matches `CUSTREC` |
  | `FREESPACE(20 10)` | 20% CI / 10% CA | Room for inserts without CI/CA splits |
  | `SHAREOPTIONS(2 3)` | Many readers + one writer | Reports can run while updates are applied |

### `CUSTLOAD.cbl`: load the customer master

Reads the text seed file and writes each customer to the KSDS in key order.

- **Batch structure:** initialize, then a processing loop, then terminate, using the **priming read** pattern, so an empty input file is handled correctly.
- **Format conversion:** the money fields in the input are readable text (`SIGN LEADING SEPARATE`). Numeric `MOVE`s convert them to **COMP-3**, the packed format used in the master file.
- **FILE STATUS checked on every OPEN and WRITE**, with 88-level condition names:

  | Status | Meaning | Action |
  |---|---|---|
  | `00` | Success | Count as written |
  | `21` | Key out of sequence | Log account, count as rejected, continue |
  | `22` | Duplicate key | Log account, count as rejected, continue |
  | other | I/O failure | Log, close files, RC 16, stop |

- **Return codes** let later job steps decide whether to run:

  | RC | Meaning |
  |---|---|
  | 0 | All records loaded |
  | 4 | Load finished, but some records were rejected (review SYSOUT) |
  | 16 | Open or I/O failure, so the load is incomplete |

  A warning code never overwrites a more serious one that has already been set.

### `CUSTCMP.JCL`: compile and link-edit

Calls IBM's **`IGYWCL`** procedure and overrides its DD statements to point at the project libraries:

| Override | Points to |
|---|---|
| `COBOL.SYSIN` | Source member `BANK.COBOL(CUSTLOAD)` |
| `COBOL.SYSLIB` | `BANK.COPYLIB`, resolving `COPY CUSTIN` / `COPY CUSTREC` |
| `LKED.SYSLMOD` | Output program object `BANK.LOADLIB(CUSTLOAD)` |

Dataset names use `&SYSUID`, so the job works for any user ID without editing.

### `CUSTRUN.JCL`: run the load

| DD | Dataset | DISP | Why |
|---|---|---|---|
| `STEPLIB` | `BANK.LOADLIB` | `SHR` | Where z/OS finds `CUSTLOAD` (otherwise abend S806) |
| `CUSTIN` | `BANK.CUSTIN` | `SHR` | Read-only input; safe to share |
| `CUSTMAST` | `BANK.CUSTMAST` | `OLD` | Exclusive use, so no job can read a half-loaded file |
| `SYSOUT` | `SYSOUT=*` | | Run summary from `DISPLAY` |

DD names match the program's `ASSIGN TO` clauses.

### `PRTCUST.JCL`: verify the load

Runs `IDCAMS PRINT INDATASET(...) DUMP`, which prints every KSDS record in hex and characters. This checks the load independently of the program's own counts. In particular, it shows that the money fields really are packed decimal.

### `CUSTUPD.cbl`: apply the day's transactions

Reads the transaction file in sequence. For each transaction it reads the matching customer **by key** (`ACCESS RANDOM`, `OPEN I-O`), validates the transaction, then either updates the record with `REWRITE` or writes it to the reject file with a reason code. One bad transaction never stops the run.

**Transaction types**

| Type | Meaning | Effect on the customer record |
|---|---|---|
| `D` | Deposit | balance + amount |
| `W` | Withdrawal | balance − amount |
| `F` | Fee | balance − amount |
| `I` | Interest | balance + amount |
| `S` | Status change | status ← new status (`A` / `F` / `C`) |

Every applied transaction also sets the last-activity date to the transaction's date. The program uses the **business date**, not the system clock, so reruns and after-midnight runs stamp the correct day.

**Business rules:** the first rule that fails decides the reject reason.

| Code | Applies to | Reject when |
|---|---|---|
| R01 | all | Account not found (VSAM status `23`) |
| R02 | all | Transaction type is not D/W/F/I/S |
| R03 | D, W, F, I | Amount is non-numeric or zero |
| R04 | D, W, F, I | Account is closed |
| R05 | W | Account is frozen |
| R06 | W | Balance is already negative |
| R07 | W | New balance would be below −(credit limit) |
| R08 | I | Account is frozen or the balance is negative |
| R09 | S | New status is not A/F/C |
| R10 | S | Closing an account with a non-zero balance |

**Design points**

- **Layered validation with a single switch.** `2100` looks up the account, `2200` runs the checks common to all types, and `2300` runs the type-specific checks. Each layer runs only if the transaction is still valid. One final `IF` either applies it (`2400`) or rejects it (`2900`), so each counter and each write happens in exactly one place.
- **No S0C7 on bad input.** The amount is checked with a `NUMERIC` class test *before* any comparison or arithmetic. The test data includes a non-numeric amount (`00012AB00`), which is rejected with R03 instead of abending the job.
- **The reject record keeps the original transaction.** All 41 bytes are copied with one group `MOVE`, so the record can be corrected and resubmitted. Copying it as plain bytes also means bad numeric data can't cause an abend.
- **FILE STATUS is checked after every READ, REWRITE and WRITE.** Status `23` on the master is a business reject (R01). Any other unexpected status is fatal: the program displays it, closes all files, and ends with RC 16.

| RC | Meaning |
|---|---|
| 0 | All transactions applied |
| 4 | Run finished, but some transactions were rejected (see `BANK.TRANREJ`) |
| 16 | Open or I/O failure, so the run is incomplete |

### `UPDRUN.JCL`: run the update

| Step | DD | Dataset | DISP | Why |
|---|---|---|---|---|
| `STEP05` (`IEFBR14`) | `REJOUT` | `BANK.TRANREJ` | `(MOD,DELETE,DELETE)` | Deletes the previous reject file whether or not it exists, so the job is safe to rerun |
| `STEP10` (`CUSTUPD`) | `STEPLIB` | `BANK.LOADLIB` | `SHR` | Program location |
| | `TRANIN` | `BANK.TRANIN` | `SHR` | Read-only input |
| | `CUSTMAST` | `BANK.CUSTMAST` | `OLD` | Exclusive, because the master is being updated |
| | `REJOUT` | `BANK.TRANREJ` | `(NEW,CATLG,DELETE)` | Created by the step; deleted if the step abends |

`UPDCMP.JCL` is the same as `CUSTCMP.JCL`, but it compiles `CUSTUPD`.

### `RPTSORT.JCL`: customer balance report

A single **DFSORT** step that produces a paged, 132-column report with a **control break on account status**. There is no COBOL program: the sort reads the KSDS directly, and `OUTFIL` formats the output.

The report was designed first as a mock-up with expected totals ([docs/CUSTPRT-layout.txt](docs/CUSTPRT-layout.txt)). Status was chosen as the break field because every test customer is in a different state, so a break on state would give one-customer groups and wouldn't test the break logic.

**Fields used:** DFSORT doesn't read copybooks, so fields are given by position (offset + 1), length and format:

| Field | Position | Length | Format | Used for |
|---|---:|---:|---|---|
| Account | 1 | 12 | `CH` | sort key (minor), detail |
| Name | 13 | 30 | `CH` | detail |
| State | 93 | 2 | `CH` | detail |
| Balance | 100 | 5 | `PD` | detail (edited), section and grand totals |
| Credit limit | 105 | 5 | `PD` | detail (edited) |
| Status | 110 | 1 | `CH` | sort key (major), section break |
| Last activity date | 119 | 8 | `CH` | detail, reformatted to `YYYY-MM-DD` |

**How the control statements map to report logic**

| Statement | What it does |
|---|---|
| `SORT FIELDS=(110,1,CH,A,1,12,CH,A)` | Orders the records by status, then account. A control break only works on sorted input. |
| `HEADER2=(...)` | Run date, title, page number, column titles and underlines at the top of every page |
| `BUILD=(...)` | Builds each detail line. `EDIT=(I,III,IIT.TTS),SIGNS=(,,,-)` turns a packed balance into `4,830.13` or `100.50-`. `132:X` pads every line to 132 so headings and trailers fit the record length. |
| `SECTIONS=(110,1,TRAILER3=(...))` | Starts a new section when the status changes, and prints a `COUNT` and `TOT` of the balance at the end of each section, including the last one |
| `TRAILER1=(...)` | Grand total count and balance once, at the end of the report |

**COBOL or DFSORT?** A COBOL version of this report needs around 300 lines: print-line records, a line counter and page-overflow routine, accumulators, the break check, and special handling for the last group at end of file. DFSORT does all of that internally, from about 40 lines of control statements. The trade-off is flexibility. DFSORT can only print what is in the record, so the report shows status `A` rather than the word `ACTIVE`, and it can't print a line for a status that has no records (such as "closed: 0"). For a straight sort-and-total report like this one, DFSORT is the simpler and faster tool. COBOL is the better choice when the report needs business logic, lookups in other files, or calculations.

### `NIGHTLY.JCL`: the nightly job stream

One job with four steps. By default, z/OS runs every later step even after an earlier step returns RC 16, so without conditions a failed update would still print a report of half-updated data. Each step therefore runs only inside an `IF` block:

| Step | Program | What it does | Runs if | Why |
|---|---|---|---|---|
| `STEP10` | IDCAMS | `REPRO` the master to `BANK.CUSTMAST.BKUP(+1)` | always | Take a copy *before* anything changes the master |
| `STEP20` | IEFBR14 | Delete last night's `BANK.TRANREJ` | `STEP10.RC = 0` | Nothing changes until the backup exists |
| `STEP30` | `UPDPROC` (CUSTUPD) | Apply the day's transactions | `STEP10.RC = 0 & STEP20.RC = 0` | Never update without a backup |
| `STEP40` | `RPTPROC` (DFSORT) | Print the balance report | `STEP30.UPDATE.RC <= 4` | RC 4 (some rejects) is a normal business day; RC 16 means the master can't be trusted |

**Design points**

- **Why a backup at all.** CUSTUPD rewrites records in place. If it fails halfway, some customers have tonight's transactions and some don't, and simply rerunning would post the same transactions twice. The backup gives a known starting point to go back to.
- **`IF/THEN/ENDIF` rather than `COND=`.** `COND` lists the condition under which a step is *skipped*, which reads as a double negative. `IF` says when a step *runs*, so each line can be checked directly against the design table above.
- **`DISP=OLD` on the master during the backup** gives the job exclusive use, so nothing else can change the master while it is being copied.
- **The backup and the update are in the same job.** JCL can only test return codes, not dates. Because the backup step is in the same job, `STEP10.RC = 0` also proves the backup was taken tonight.
- **`STEP30.UPDATE.RC`:** when a step runs a procedure, the condition names both the job step and the procedure step.
- **On failure, the stream stops and a person decides.** A restore can put the data back, but only a person can find out *why* the update failed. Rerunning before that is fixed would probably fail the same way. The operator has a prepared `RESTORE` job ready for that decision.

### `DEFGDG.JCL`: backup generations

A one-time IDCAMS job that defines the **generation data group** base `BANK.CUSTMAST.BKUP`. Each NIGHTLY run writes a new generation with `BKUP(+1)`, so a backup never replaces the previous one, and no delete step is needed before it.

| Parameter | Meaning |
|---|---|
| `LIMIT(7)` | Keep the last 7 backups. When an 8th is created, the oldest is removed automatically. |
| `NOEMPTY` | When the limit is reached, remove only the oldest generation (`EMPTY` would remove all of them) |
| `SCRATCH` | Delete the removed generation from disk, not just from the catalog |

`BKUP(0)` is the most recent generation, `BKUP(-1)` the one before it, and so on. The SYSIN uses `SYMBOLS=JCLONLY`, so `&SYSUID` also works inside the IDCAMS commands.

### `RESTORE.JCL`: put the master back

The prepared job for an operator to run after NIGHTLY fails in the update step. It restores `BKUP(0)`, the copy that the failed run took just before its update.

| Step | What it does | Runs if |
|---|---|---|
| `STEP05` | `PRINT INFILE(...) COUNT(1)`: read one record of the backup | always |
| `STEP10` | `DELETE` and `DEFINE` the master cluster, empty | `STEP05.RC = 0` |
| `STEP20` | `REPRO` from `BKUP(0)` into the master | `STEP10.RC = 0` |

- **Check the backup before deleting anything.** If the backup were missing, a restore that deleted the master first would leave the bank with an empty master and nothing to restore. STEP05 fails first instead (a JCL error if the backup is missing, RC 4 if it is empty), and the master is never touched.
- **Delete and define rather than `REPRO REPLACE`.** Copying into a non-empty KSDS causes duplicate-key errors, and `REPLACE` would leave any records that were added after the backup. An empty cluster makes the master match the backup exactly.
- **Two IDCAMS steps rather than one.** The system allocates a step's DD statements when the step starts. STEP20's `CUSTMAST` DD has to refer to the newly defined cluster, so it must be in a step that starts after the define.

### Procedures and control statements: `UPDPROC`, `RPTPROC`, `CUSTRPT`

The update and report steps are stored once, as **cataloged procedures** in `BANK.PROCLIB`. NIGHTLY finds them through `JCLLIB ORDER=` and runs each with one line (`EXEC UPDPROC`). In the job output, the expanded procedure statements are marked `XX`.

The DFSORT control statements are no longer in-stream data. They are in the member `BANK.CNTL(CUSTRPT)`, and `RPTPROC` points `SYSIN` at it. The report layout can then be changed without editing any JCL.

`UPDRUN` and `RPTSORT` are the standalone jobs from the earlier steps of the project, kept with their JCL inline as originally written. `NIGHTLY` is the production version of the same steps. The duplication showed why procedures matter: during development, one copy of the report statements lost a blank line that the other copy still had, so the same report printed differently depending on the job.

### Automation scripts (`scripts/`)

Z Xplore has no job scheduler (such as Control-M or TWS), so PowerShell scripts take its place. They do what a scheduler does: submit a job, wait for it to finish, read the return code, and decide what happens next.

**`BankJobs.ps1`: `Submit-BankJob`.** The building block the other scripts use. It submits a JCL file with `zowe zos-jobs submit local-file --wait-for-output --rfj` and converts the JSON result into a PowerShell object.

Zowe reports the return code as **text**, not as a number, and its form depends on how the job ended:

| How the job ended | `retcode` from Zowe | `Rc` returned by the function |
|---|---|---|
| Normally | `CC 0000`, `CC 0004`, `CC 0016` | `0`, `4`, `16` |
| JCL error | `JCL ERROR` | `$null` |
| Abend | `ABEND S806`, `ABEND S0C7` | `$null` |

The function only converts the normal `CC nnnn` form into a number, using `-match '^CC (\d{4})$'`. Everything else becomes `$null`, so an abend can never be mistaken for a good return code. Callers check `$null -ne $r.Rc` before any numeric comparison, because in PowerShell `$null -le 4` is True. This was tested with a job that abended with S806: the function returned `$null`.

**`run-nightly.ps1`: run the nightly stream.**

| NIGHTLY result | Action | Exit code |
|---|---|---|
| RC 0 | Download the output and reject file: "all transactions applied" | 0 |
| RC 4 | Download the output and reject file: "review the rejects" | 0 |
| anything else, including an abend | Download the output to investigate: "consider running RESTORE" | 1 |

The script's **exit code** is the same idea as a step's return code, one level up: a scheduler, a CI pipeline or another script reads `$LASTEXITCODE` rather than the messages. The reject file is downloaded only on success: if the update never ran, `BANK.TRANREJ` would be last night's file. Zowe saves each run's spool under its own job ID (`output/JOBnnnnn/UPDATE/STEP30/SYSOUT.txt`), so earlier results are never overwritten.

**`test-e2e.ps1`: automated end-to-end test.** A return code only says that a job ran. This test also checks **what it produced**:

1. `DEFCUST` must end with RC 0, then `CUSTRUN` with RC 0, then `NIGHTLY` with **exactly** RC 4. The 23 test transactions are designed to produce rejects, so RC 0 would also be a failure. The test stops at the first wrong return code.
2. Download the output, then check the results:

   | Check | Where |
   |---|---|
   | `RECORDS APPLIED: 00011` | CUSTUPD SYSOUT |
   | `RECORDS REJECTED: 00012` | CUSTUPD SYSOUT |
   | Exactly 12 records | the downloaded reject file |
   | Grand total `22,194.63` | the report (`RPTOUT`) |

3. Print `PASS` or `FAIL` for every check. All checks always run, so one run shows every failure. The test ends with exit code 0 only if all of them passed.

The test resets the master every time, which is what makes it repeatable: each run starts from the same known data. Text checks use `Select-String -SimpleMatch`, because in a regular expression the `.` in `22,194.63` would match any character.

**Limitation:** the test runs the members that are **on the mainframe**. After changing a program, procedure or the CNTL member, upload it (and recompile programs) before running the test, or it will test the old version.

---

## Results

`CUSTRUN` output (`CC 0000`):

```
 RECORDS READ: 00006
 RECORDS WRITTEN: 00006
 RECORDS REJECTED: 00000
 ALL RECORDS PROCESSED SUCCESSFULLY
```

`PRTCUST` dump excerpt for account `000000100002`. The balance at offset 99 (`X'63'`) is `00 00 07 55 0D`, packed decimal for **−75.50** (sign nibble `D` = negative):

```
 000060  F2F0F500 0007550D 00025000 0CC1F2F0 ...   *205.......&..A20...*
```

IDCAMS reported `NUMBER OF RECORDS PROCESSED WAS 6`, which matches the program's count.

### Transaction update (`UPDRUN`)

`data/TRANIN.txt` is a test plan: 23 transactions, each designed to test one rule, with the expected outcome worked out **before** the program was run. It covers every reject code, plus these cases:

- **Order matters:** a withdrawal from a frozen account is rejected (R05). A status change then unfreezes the account, and the same withdrawal is applied. This shows that each transaction sees the updated record.
- **Exact boundary:** a withdrawal that leaves the balance *exactly* at −(credit limit) is applied, while one that goes 1 cent past it is rejected (R07).
- **Rules apply only to their own types:** status changes carry a zero amount and must *not* be rejected by R03.

`UPDRUN` output (`STEP05 CC 0000`, `STEP10 CC 0004`):

```
 RECORDS READ: 00023
 RECORDS APPLIED: 00011
 RECORDS REJECTED: 00012
```

Reject file `BANK.TRANREJ` (original transaction, reason code, description):

```
000000100001X000001000 20261116T000000004 R02 INVALID TRANSACTION TYPE
000000100001D000000000 20261116T000000005 R03 AMOUNT MUST BE GREATER THAN ZERO
000000100001D00012AB00 20261116T000000006 R03 AMOUNT NOT NUMERIC
000000100001W001483014 20261116T000000007 R07 WITHDRAWAL EXCEEDS CREDIT LIMIT
000000100002W000001000 20261116T000000009 R06 INSUFFICIENT FUNDS FOR WITHDRAWAL
000000100002I000000100 20261116T000000010 R08 NO INTEREST: FROZEN OR NEGATIVE BALANCE
000000100003W000010000 20261116T000000011 R05 WITHDRAWAL NOT ALLOWED: FROZEN ACCOUNT
000000100003I000002000 20261116T000000013 R08 NO INTEREST: FROZEN OR NEGATIVE BALANCE
000000100004D000010000 20261116T000000016 R04 INVALID ACTIONS FOR CLOSED ACCOUNT
000000100004S000000000C20261116T000000019 R10 CANNOT CLOSE ACCOUNT:NON ZERO BALANCE
000000100005S000000000X20261116T000000021 R09 INVALID NEW STATUS
999999999999D000010000 20261116T000000023 R01 ACCOUNT NOT FOUND
```

Customer master before and after, decoded from the `PRTCUST` hex dumps. All six records match the expected results, and every record's last-activity date was set to `20261116`:

| Account | Before | After | Status | Packed balance after (offset 99) |
|---|---:|---:|---|---|
| Chen | 4,525.30 | 4,830.13 | A | `00 04 83 01 3C` |
| Okafor | −75.50 | −100.50 | A | `00 00 10 05 0D` |
| Martinez | 21,500.00 | 21,650.00 | F → **A** | `00 21 65 00 0C` |
| Whitaker | 0.00 | 50.00 | C → **A** | `00 00 05 00 0C` |
| Nair | 988.12 | −3,000.00 | A | `00 03 00 00 0D` |
| Hayes | −1,200.00 | −1,235.00 | F | `00 01 23 50 0D` |

### Customer balance report (`RPTSORT`)

`RPTSORT` output (`CC 0000`), shown without the ASA carriage-control column. The section totals and the grand total match the values worked out by hand in the layout document: active 23,429.63 + frozen −1,235.00 = 22,194.63.

```
RUN DATE: 2026-11-30             BANK BATCH - CUSTOMER BALANCE REPORT                PAGE:    1

ACCOUNT        NAME                             ST         BALANCE   CREDIT LIMIT     LAST ACT
------------   ------------------------------   --   -------------   ------------   ----------
000000100001   CHEN, MARGARET                   TX       4,830.13       10,000.00   2026-11-16
000000100002   OKAFOR, DAVID R                  OR         100.50-       2,500.00   2026-11-16
000000100003   MARTINEZ, SOFIA                  IL      21,650.00       50,000.00   2026-11-16
000000100004   WHITAKER, JAMES T                OH          50.00        5,000.00   2026-11-16
000000100005   NAIR, PRIYA                      CA       3,000.00-       3,000.00   2026-11-16

     STATUS A               ACCOUNTS:     5             23,429.63

000000100006   HAYES, ROBERT                    VT       1,235.00-       1,000.00   2026-11-16

     STATUS F               ACCOUNTS:     1              1,235.00-

                                                ==================
     GRAND TOTAL            ACCOUNTS:     6             22,194.63

                         *** END OF REPORT ***
```

`OUTFIL` normally starts `TRAILER1` on a new page (carriage control `1`). `BLKCCT1` keeps the grand total on the same page as the details.

### Nightly stream (`NIGHTLY`)

Each run was started from a freshly loaded master (`DEFCUST`, then `CUSTRUN`), so the results can be compared with the standalone jobs.

**Normal run:** all four steps ran, and the job ended with `CC 0004` (the highest step return code):

```
IEF142I NIGHTLY STEP10 - STEP WAS EXECUTED - COND CODE 0000
IEF142I NIGHTLY STEP20 - STEP WAS EXECUTED - COND CODE 0000
IEF142I NIGHTLY UPDATE STEP30 - STEP WAS EXECUTED - COND CODE 0004
IEF142I NIGHTLY REPORT STEP40 - STEP WAS EXECUTED - COND CODE 0000
```

The update counts (23 read, 11 applied, 12 rejected) and the report's grand total (22,194.63) are the same as for `UPDRUN` and `RPTSORT`. They are also the same before and after the steps were moved into procedures.

**Forced update failure:** for this test, the update's `CUSTMAST` DD was pointed at the sequential seed file instead of the KSDS. CUSTUPD failed to open it (file status `37`), ended with RC 16, and the report step was skipped:

```
IEC161I 076-002,NIGHTLY,STEP30,CUSTMAST,,,Z89616.BANK.CUSTIN
IEF142I NIGHTLY STEP30 - STEP WAS EXECUTED - COND CODE 0016
IEF206I NIGHTLY STEP40 - STEP WAS NOT RUN BECAUSE OF CONDITIONAL EXPRESSION ON STATEMENT 19
```

**Restore:** NIGHTLY was run a second time on an already-updated master, which posted the same transactions twice. `RESTORE` (all three steps `CC 0000`) then brought the master back from that run's backup:

| | Before the run | After the run | After `RESTORE` |
|---|---:|---:|---:|
| Chen | 4,830.13 | −9,695.18 | 4,830.13 |
| Okafor | −100.50 | −125.50 | −100.50 |
| Martinez | 21,650.00 | 21,720.00 | 21,650.00 |
| Whitaker | 50.00 | 200.00 | 50.00 |
| Hayes | −1,235.00 | −1,270.00 | −1,235.00 |
| **Grand total** | **22,194.63** | **7,829.32** | **22,194.63** |

### Automated test (`test-e2e.ps1`)

One command runs the full cycle on z/OS and checks the results. Output (job IDs vary):

```
Your result for DEFCUST JOBnnnnn is CC 0000
Customer master defined successfully
Your result for CUSTRUN JOBnnnnn is CC 0000
Masterfile loaded data successfully
Your result for NIGHTLY JOBnnnnn is CC 0004
NIGHTLY got a RC 4. Downloading the output into your output folder
PASS  11 transactions applied
PASS  12 transactions rejected
PASS  12 records in TRANREJ
PASS  Report grand total 22,194.63
ALL CHECKS PASSED
```

Exit code `0`.

---

## Mainframe datasets

| Dataset | Type | RECFM | LRECL | BLKSIZE | Contents |
|---|---|---|---|---|---|
| `BANK.COBOL` | PDSE | FB | 80 | 27920 | COBOL source |
| `BANK.COPYLIB` | PDSE | FB | 80 | 27920 | Copybooks |
| `BANK.JCL` | PDSE | FB | 80 | 27920 | JCL |
| `BANK.PROCLIB` | PDSE | FB | 80 | 27920 | Cataloged procedures (`UPDPROC`, `RPTPROC`) |
| `BANK.CNTL` | PDSE | FB | 80 | 27920 | Control statements (`CUSTRPT`) |
| `BANK.LOADLIB` | PDSE | U | 0 | 32760 | Program objects (Enterprise COBOL V5+ requires PDSE) |
| `BANK.CUSTIN` | PS | FB | 136 | 27880 | Seed input data |
| `BANK.CUSTMAST` | VSAM KSDS | | 200 | | Customer master |
| `BANK.TRANIN` | PS | FB | 41 | 27962 | Daily transactions |
| `BANK.TRANREJ` | PS | FB | 86 | 27950 | Rejected transactions (created by `UPDRUN` / `NIGHTLY`) |
| `BANK.CUSTMAST.BKUP` | GDG base | | | | Up to 7 nightly backups of the master |
| `BANK.CUSTMAST.BKUP.GnnnnV00` | PS | FB | 200 | 27800 | One backup generation (created by `NIGHTLY`) |

Block sizes are the largest multiple of LRECL that fits in a 3390 half-track (27998 bytes).

---

## Record layouts

### Customer master: `CUSTREC` (VSAM KSDS, 200 bytes)

| Offset | Len | Field | PIC | Notes |
|---:|---:|---|---|---|
| 0 | 12 | `CUST-ACC-NO` | `X(12)` | **Key** |
| 12 | 30 | `CUST-NAME` | `X(30)` | |
| 42 | 30 | `CUST-STREET` | `X(30)` | Part of `CUST-ADDRESS` |
| 72 | 20 | `CUST-CITY` | `X(20)` | |
| 92 | 2 | `CUST-STATE` | `X(2)` | |
| 94 | 5 | `CUST-ZIP` | `X(5)` | Text, so leading zeros are kept |
| 99 | 5 | `CUST-BALANCE` | `S9(7)V99 COMP-3` | Packed decimal |
| 104 | 5 | `CUST-CREDIT-LIMIT` | `S9(7)V99 COMP-3` | Packed decimal |
| 109 | 1 | `CUST-ACCT-STATUS` | `X(1)` | `A` active, `F` frozen, `C` closed |
| 110 | 8 | `CUST-ACCT-OPEN-DATE` | `9(8)` | `YYYYMMDD` |
| 118 | 8 | `CUST-ACCT-LAST-ACT-DATE` | `9(8)` | `YYYYMMDD` |
| 126 | 74 | `FILLER` | `X(74)` | Reserved for future fields |

### Seed input: `CUSTIN` (sequential text, 136 bytes)

The same fields as `CUSTREC`, but every field is plain text, so the file can be written in an editor and uploaded with EBCDIC conversion. Each money field takes 10 bytes: a sign character followed by 9 digits, with an implied decimal point (e.g. `-000007550` = −$75.50).

| Columns | Field |
|---|---|
| 1–12 | Account number |
| 13–42 | Name |
| 43–72 | Street |
| 73–92 | City |
| 93–94 | State |
| 95–99 | ZIP |
| 100–109 | Balance |
| 110–119 | Credit limit |
| 120 | Status |
| 121–128 | Open date |
| 129–136 | Last activity date |

### Transaction: `TRANREC` (sequential text, 41 bytes)

| Columns | Field | PIC | Notes |
|---|---|---|---|
| 1–12 | `TRAN-ACC-NO` | `X(12)` | Customer key |
| 13 | `TRAN-TYPE` | `X(1)` | `D` `W` `F` `I` `S` (88-levels) |
| 14–22 | `TRAN-AMOUNT` | `9(7)V99` | Unsigned; the type decides the direction |
| 23 | `TRAN-NEW-STATUS` | `X(1)` | Used only by `S` transactions |
| 24–31 | `TRAN-DATE` | `9(8)` | `YYYYMMDD`, the business date |
| 32–41 | `TRAN-ID` | `X(10)` | Unique transaction reference |

### Rejected transaction: `REJREC` (sequential text, 86 bytes)

| Columns | Field | PIC | Notes |
|---|---|---|---|
| 1–41 | `REJ-TRAN-DATA` | `X(41)` | The original transaction, byte for byte |
| 42 | `FILLER` | `X(1)` | Space |
| 43–45 | `REJ-REASON-CODE` | `X(3)` | `R01`–`R10` |
| 46 | `FILLER` | `X(1)` | Space |
| 47–86 | `REJ-REASON-DESC` | `X(40)` | Readable explanation |

### Sample data

The six test customers in `data/CUSTIN.txt` cover a normal account, negative balances, frozen and closed accounts, a zero balance, an account over its credit limit, and a ZIP code with a leading zero. The 23 transactions in `data/TRANIN.txt` are described under [Results](#transaction-update-updrun).

---

## Running it

Prerequisites: Zowe CLI configured with a z/OSMF profile for your z/OS system, and the libraries above allocated. All JCL uses `&SYSUID` for the high-level qualifier, so no edits are needed there. In the commands below, replace `YOURID` with your own user ID.

```powershell
# 1. Upload source, copybooks and seed data
zowe zos-files upload file-to-data-set "src/CUSTLOAD.cbl"     "YOURID.BANK.COBOL(CUSTLOAD)"
zowe zos-files upload file-to-data-set "copybooks/CUSTIN.cpy"  "YOURID.BANK.COPYLIB(CUSTIN)"
zowe zos-files upload file-to-data-set "copybooks/CUSTREC.cpy" "YOURID.BANK.COPYLIB(CUSTREC)"
zowe zos-files upload file-to-data-set "data/CUSTIN.txt"       "YOURID.BANK.CUSTIN"

# 2. Define (or redefine) the customer master KSDS
zowe zos-jobs submit local-file "jcl/DEFCUST.JCL" --view-all-spool-content

# 3. Compile and link-edit CUSTLOAD
zowe zos-jobs submit local-file "jcl/CUSTCMP.JCL" --view-all-spool-content

# 4. Load the KSDS
zowe zos-jobs submit local-file "jcl/CUSTRUN.JCL" --view-all-spool-content

# 5. Verify the contents
zowe zos-jobs submit local-file "jcl/PRTCUST.JCL" --view-all-spool-content

# 6. Upload the transaction program, copybooks and test transactions
zowe zos-files upload file-to-data-set "src/CUSTUPD.cbl"       "YOURID.BANK.COBOL(CUSTUPD)"
zowe zos-files upload file-to-data-set "copybooks/TRANREC.cpy" "YOURID.BANK.COPYLIB(TRANREC)"
zowe zos-files upload file-to-data-set "copybooks/REJREC.cpy"  "YOURID.BANK.COPYLIB(REJREC)"
zowe zos-files upload file-to-data-set "data/TRANIN.txt"       "YOURID.BANK.TRANIN"

# 7. Compile CUSTUPD, apply the transactions, and verify
zowe zos-jobs submit local-file "jcl/UPDCMP.JCL" --view-all-spool-content
zowe zos-jobs submit local-file "jcl/UPDRUN.JCL" --view-all-spool-content
zowe zos-files view data-set "YOURID.BANK.TRANREJ"
zowe zos-jobs submit local-file "jcl/PRTCUST.JCL" --view-all-spool-content

# 8. Print the customer balance report (read-only, can be rerun at any time)
zowe zos-jobs submit local-file "jcl/RPTSORT.JCL" --view-all-spool-content

# 9. Set up the nightly stream: procedures, report statements, backup GDG (one time)
zowe zos-files upload file-to-data-set "proc/UPDPROC.JCL"  "YOURID.BANK.PROCLIB(UPDPROC)"
zowe zos-files upload file-to-data-set "proc/RPTPROC.JCL"  "YOURID.BANK.PROCLIB(RPTPROC)"
zowe zos-files upload file-to-data-set "cntl/CUSTRPT.TXT"  "YOURID.BANK.CNTL(CUSTRPT)"
zowe zos-jobs submit local-file "jcl/DEFGDG.JCL" --view-all-spool-content

# 10. Run the nightly stream
zowe zos-jobs submit local-file "jcl/NIGHTLY.JCL" --view-all-spool-content
zowe zos-files list data-set "YOURID.BANK.CUSTMAST.BKUP.*"

# Only if NIGHTLY fails in STEP30: restore the master from the latest backup
zowe zos-jobs submit local-file "jcl/RESTORE.JCL" --view-all-spool-content
```

### With the scripts

Once everything above has been uploaded and compiled, the scripts replace the manual submits. First set `$hlq` at the top of `run-nightly.ps1` and `test-e2e.ps1` to your own user ID. The scripts work out their other paths from their own location, so they can be started from any folder.

```powershell
# Run the nightly stream; output goes to output\
.\scripts\run-nightly.ps1
$LASTEXITCODE          # 0 = completed (RC 0 or 4), 1 = failed

# Automated end-to-end test (resets the master: DEFCUST, CUSTRUN, NIGHTLY, then checks)
.\scripts\test-e2e.ps1
$LASTEXITCODE          # 0 = all checks passed
```

> **Rerunning the load:** run `DEFCUST` before `CUSTRUN`. `CUSTLOAD` opens the KSDS for `OUTPUT`, which expects an empty cluster.
>
> **Rerunning the update:** run `DEFCUST`, then `CUSTRUN`, then `UPDRUN` or `NIGHTLY`. Applying the same transactions twice to the same master would post them twice (for example, a second +$500 deposit).
>
> **Updating a procedure or the report layout:** edit the local file, then upload it again. Jobs read `BANK.PROCLIB` and `BANK.CNTL` on the mainframe, not the local copies.

---

## Author

**Blake Morgan**, building toward a mainframe engineering role.
[LinkedIn](https://www.linkedin.com/in/blake-morgan-123589164/)
