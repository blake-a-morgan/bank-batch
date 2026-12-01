//DEFGDG  JOB (ACCT),CLASS=A,MSGCLASS=X,NOTIFY=&SYSUID
//*********************************************************************
//* JOB: DEFGDG
//* PURPOSE: DEFINE GENERATION DATA GROUP FOR CUSTOMER MASTER
//* AUTHOR: BLAKE MORGAN
//* DATE: 2026-12-1
//*********************************************************************
//* 
//STEP10   EXEC PGM=IDCAMS
//SYSPRINT DD   SYSOUT=*
//SYSIN    DD   *,SYMBOLS=JCLONLY
    DELETE &SYSUID..BANK.CUSTMAST.BKUP
    IF LASTCC <=8 THEN -
     DO
          SET MAXCC = 0
     END
    DEFINE GENERATIONDATAGROUP -
          (NAME(&SYSUID..BANK.CUSTMAST.BKUP) -
          LIMIT(7) -
          NOEMPTY -
          SCRATCH)