//RESTORE  JOB (ACCT),CLASS=A,MSGCLASS=X,NOTIFY=&SYSUID
//*********************************************************************
//* JOB: Restore
//* PURPOSE: RUN ONLY AFTER NIGHTLY FAILS IN STEP30 - RESTORES BKUP(0)
//* AUTHOR: BLAKE MORGAN
//* DATE: 2026-12-2
//*********************************************************************
//STEP05   EXEC PGM=IDCAMS
//SYSPRINT DD   SYSOUT=*
//CUSTBKUP DD   DSN=&SYSUID..BANK.CUSTMAST.BKUP(0),DISP=SHR
//SYSIN    DD   *
  PRINT INFILE(CUSTBKUP) COUNT(1)
/*
//CHKBKUP  IF (STEP05.RC = 0) THEN
//STEP10 EXEC PGM=IDCAMS
//SYSPRINT DD SYSOUT=*
//SYSIN DD *,SYMBOLS=JCLONLY
  DELETE &SYSUID..BANK.CUSTMAST CLUSTER PURGE
  IF LASTCC <= 8 THEN -
    DO
        SET MAXCC = 0
    END
  DEFINE CLUSTER (NAME(&SYSUID..BANK.CUSTMAST) -
         INDEXED                             -
         KEYS(12 0)                          -
         RECORDSIZE(200 200)                 -
         TRACKS(5 5)                         -
         SHAREOPTIONS(2 3)                   -
         FREESPACE(20 10)                    -
          )                                  -
          INDEX                              -
         (NAME(&SYSUID..BANK.CUSTMAST.INDEX))  -
         DATA                                -
         (NAME(&SYSUID..BANK.CUSTMAST.DATA))
/*
//         ENDIF
//CHKMAST  IF (STEP10.RC = 0) THEN
//STEP20   EXEC PGM=IDCAMS
//SYSPRINT DD   SYSOUT=*
//CUSTBKUP DD   DSN=&SYSUID..BANK.CUSTMAST.BKUP(0),DISP=SHR
//CUSTMAST DD   DSN=&SYSUID..BANK.CUSTMAST,DISP=OLD
//SYSIN    DD   *
  REPRO INFILE(CUSTBKUP) OUTFILE(CUSTMAST)
/*
//         ENDIF
//
