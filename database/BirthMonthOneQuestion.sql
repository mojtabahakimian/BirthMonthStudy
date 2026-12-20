/* =====================================================================
   BirthMonthOneQuestion — SQL Server database script
   One-question follow-up study (Shahrivar / perfectionism): same schema
   as database/BirthMonthStudy.sql, its own database, 2 statements
   (the question + one attention check) and no open questions.
   Generated from BirthMonthStudy.sql; keep the schema parts in sync.

   Requirements : SQL Server 2016 SP1 or newer (uses CREATE OR ALTER).
   How to run   : open in SSMS (or sqlcmd) and execute the whole file.
                  It is safe to run again: existing tables and data are kept,
                  question texts are updated from the seed below.

   Blinding note: the birth month and the other profile answers are NOT
   stored in readable form. The browser encrypts them with the third
   party's public key before sending, so they live only in
   Participants.EncryptedProfile and can be opened only with the third
   party's private key (tools/decrypt.html).
   ===================================================================== */

SET NOCOUNT ON;
-- Required for the filtered indexes below. SSMS sets these by default, sqlcmd does not.
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF DB_ID(N'BirthMonthOneQuestion') IS NULL
    CREATE DATABASE BirthMonthOneQuestion COLLATE Persian_100_CI_AI;
GO

USE BirthMonthOneQuestion;
GO

/* ---------------------------------------------------------------------
   1. Questions: the 50 rated statements (section B) and 3 open
      questions (section C). Month mapping is deliberately NOT stored here.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Questions', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Questions
    (
        QuestionCode   VARCHAR(4)      NOT NULL CONSTRAINT PK_Questions PRIMARY KEY,
        Section        CHAR(1)         NOT NULL CONSTRAINT CK_Questions_Section CHECK (Section IN ('B', 'C')),
        SortOrder      SMALLINT        NOT NULL,
        QuestionText   NVARCHAR(1000)  NOT NULL,
        ExpectedValue  TINYINT         NULL,   -- only for the attention-check statement (Q02)
        IsActive       BIT             NOT NULL CONSTRAINT DF_Questions_IsActive DEFAULT (1)
    );
END
GO

/* ---------------------------------------------------------------------
   2. Invite tokens. Only the SHA-256 hash of each token is stored; the
      plain tokens stay with the third party (tools/keygen.html).
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.InviteTokens', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.InviteTokens
    (
        TokenHash      CHAR(64)        NOT NULL CONSTRAINT PK_InviteTokens PRIMARY KEY,
        CreatedAtUtc   DATETIME2(0)    NOT NULL CONSTRAINT DF_InviteTokens_CreatedAtUtc DEFAULT (SYSUTCDATETIME()),
        UsedAtUtc      DATETIME2(0)    NULL
    );
END
GO

/* ---------------------------------------------------------------------
   3. Participants: one row per session. PublicCode (P01, P02, ...) is
      given only when the questionnaire is completed, so completed
      participants are numbered without gaps (matches the Excel workbook).
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Participants', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Participants
    (
        ParticipantId      INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_Participants PRIMARY KEY,
        SessionId          UNIQUEIDENTIFIER   NOT NULL CONSTRAINT UQ_Participants_SessionId UNIQUE,
        PublicCode         VARCHAR(10)        NULL,
        TokenHash          CHAR(64)           NULL CONSTRAINT FK_Participants_InviteTokens REFERENCES dbo.InviteTokens (TokenHash),
        Status             VARCHAR(10)        NOT NULL CONSTRAINT DF_Participants_Status DEFAULT ('Started')
                                              CONSTRAINT CK_Participants_Status CHECK (Status IN ('Started', 'Completed')),
        QuestionOrder      NVARCHAR(MAX)      NOT NULL,   -- JSON: {"s":[statement codes in display order],"o":[open codes]}
        StartedAtUtc       DATETIME2(0)       NOT NULL CONSTRAINT DF_Participants_StartedAtUtc DEFAULT (SYSUTCDATETIME()),
        SubmittedAtUtc     DATETIME2(0)       NULL,
        ClientDurationSec  INT                NULL,
        IpHash             CHAR(64)           NULL,       -- salted hash, used only to flag possible duplicates
        UserAgent          NVARCHAR(300)      NULL,
        EncryptedProfile   VARCHAR(1024)      NULL        -- base64 RSA-OAEP ciphertext (birth data, belief, age, gender, integrity hash)
    );
END
GO

-- Created separately so that running the script again repairs a missing index.
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_Participants_PublicCode' AND object_id = OBJECT_ID(N'dbo.Participants'))
    CREATE UNIQUE INDEX UX_Participants_PublicCode
        ON dbo.Participants (PublicCode) WHERE PublicCode IS NOT NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_Participants_Token_Completed' AND object_id = OBJECT_ID(N'dbo.Participants'))
    CREATE UNIQUE INDEX UX_Participants_Token_Completed
        ON dbo.Participants (TokenHash) WHERE TokenHash IS NOT NULL AND Status = 'Completed';
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Participants_Token_Status' AND object_id = OBJECT_ID(N'dbo.Participants'))
    CREATE INDEX IX_Participants_Token_Status
        ON dbo.Participants (TokenHash, Status);
GO

/* ---------------------------------------------------------------------
   4. Answers to the statements (0..10). This study has no open questions.
      DisplayPosition records where the item appeared for that person.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.Answers', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Answers
    (
        ParticipantId    INT         NOT NULL CONSTRAINT FK_Answers_Participants REFERENCES dbo.Participants (ParticipantId),
        QuestionCode     VARCHAR(4)  NOT NULL CONSTRAINT FK_Answers_Questions REFERENCES dbo.Questions (QuestionCode),
        Value            TINYINT     NOT NULL CONSTRAINT CK_Answers_Value CHECK (Value BETWEEN 0 AND 10),
        DisplayPosition  SMALLINT    NOT NULL,
        CONSTRAINT PK_Answers PRIMARY KEY (ParticipantId, QuestionCode)
    );
END
GO

IF OBJECT_ID(N'dbo.OpenAnswers', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.OpenAnswers
    (
        ParticipantId    INT             NOT NULL CONSTRAINT FK_OpenAnswers_Participants REFERENCES dbo.Participants (ParticipantId),
        QuestionCode     VARCHAR(4)      NOT NULL CONSTRAINT FK_OpenAnswers_Questions REFERENCES dbo.Questions (QuestionCode),
        AnswerText       NVARCHAR(2000)  NOT NULL,
        DisplayPosition  SMALLINT        NOT NULL,
        CONSTRAINT PK_OpenAnswers PRIMARY KEY (ParticipantId, QuestionCode)
    );
END
GO

/* ---------------------------------------------------------------------
   5. Audit log (exports, token uploads, ...).
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.AuditLog', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.AuditLog
    (
        LogId     BIGINT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_AuditLog PRIMARY KEY,
        AtUtc     DATETIME2(0)          NOT NULL CONSTRAINT DF_AuditLog_AtUtc DEFAULT (SYSUTCDATETIME()),
        Action    VARCHAR(50)           NOT NULL,
        Detail    NVARCHAR(500)         NULL,
        IpHash    CHAR(64)              NULL
    );
END
GO

/* ---------------------------------------------------------------------
   6. Sequence for participant codes.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'dbo.ParticipantCodeSeq', N'SO') IS NULL
    CREATE SEQUENCE dbo.ParticipantCodeSeq AS INT START WITH 1 INCREMENT BY 1 NO CACHE;
GO

/* ---------------------------------------------------------------------
   7. Question seed (insert new, update text of existing).
   --------------------------------------------------------------------- */
MERGE dbo.Questions AS target
USING (VALUES
    ('Q01', 'B', 1, N'وقتی یک متن می‌خوانی، وارد یک اتاق می‌شوی یا یک فایل کاری می‌بینی، ناخودآگاه اولین چیزی که چشمت را می‌گیرد یک غلط املایی، کج بودن یک تابلو یا بی‌نظمیِ ریزش است—طوری که تا درستش نکنی ذهنت آرام نمی‌گیرد؟', NULL),
    ('Q02', 'B', 2, N'برای اطمینان از دقت در خواندن، لطفاً به این مورد دقیقاً عدد ۳ بدهید.', 3)
) AS source (QuestionCode, Section, SortOrder, QuestionText, ExpectedValue)
ON target.QuestionCode = source.QuestionCode
WHEN MATCHED THEN
    UPDATE SET Section = source.Section,
               SortOrder = source.SortOrder,
               QuestionText = source.QuestionText,
               ExpectedValue = source.ExpectedValue,
               IsActive = 1
WHEN NOT MATCHED BY TARGET THEN
    INSERT (QuestionCode, Section, SortOrder, QuestionText, ExpectedValue, IsActive)
    VALUES (source.QuestionCode, source.Section, source.SortOrder, source.QuestionText, source.ExpectedValue, 1)
WHEN NOT MATCHED BY SOURCE THEN
    UPDATE SET IsActive = 0;
GO

/* ---------------------------------------------------------------------
   8. Views for SSMS (the application does not need them).
   --------------------------------------------------------------------- */

-- One row per completed participant, columns in the same order as
-- sheet 3 of the one-question workbook (Q01, Q02). No birth data.
CREATE OR ALTER VIEW dbo.vw_CompletedResponses
AS
SELECT
    p.PublicCode,
    p.SubmittedAtUtc,
    DATEDIFF(SECOND, p.StartedAtUtc, p.SubmittedAtUtc) AS DurationSec,
    a.[Q01], a.[Q02]
FROM dbo.Participants AS p
JOIN
(
    SELECT ParticipantId, QuestionCode, Value FROM dbo.Answers
) AS src
PIVOT
(
    MAX(Value) FOR QuestionCode IN ([Q01], [Q02])
) AS a ON a.ParticipantId = p.ParticipantId
WHERE p.Status = 'Completed';
GO

-- Progress at a glance.
CREATE OR ALTER VIEW dbo.vw_StudyProgress
AS
SELECT
    (SELECT COUNT(*) FROM dbo.Participants WHERE Status = 'Started')   AS InProgress,
    (SELECT COUNT(*) FROM dbo.Participants WHERE Status = 'Completed') AS Completed,
    (SELECT COUNT(*) FROM dbo.InviteTokens)                            AS TokensIssued,
    (SELECT COUNT(*) FROM dbo.InviteTokens WHERE UsedAtUtc IS NOT NULL) AS TokensUsed;
GO

/* ---------------------------------------------------------------------
   9. (Optional) a dedicated SQL login for the web application.
      Uncomment, choose a strong password, and use it in the
      connection string instead of Windows authentication.
   --------------------------------------------------------------------- */
/*
USE master;
CREATE LOGIN BirthMonthOneQuestionApp WITH PASSWORD = N'CHANGE-ME-Strong#Password1', CHECK_POLICY = ON;
GO
USE BirthMonthOneQuestion;
CREATE USER BirthMonthOneQuestionApp FOR LOGIN BirthMonthOneQuestionApp;
ALTER ROLE db_datareader ADD MEMBER BirthMonthOneQuestionApp;
ALTER ROLE db_datawriter ADD MEMBER BirthMonthOneQuestionApp;
GRANT UPDATE ON SEQUENCE::dbo.ParticipantCodeSeq TO BirthMonthOneQuestionApp;
GO
*/

/* If the web app runs under IIS with Windows authentication to SQL Server,
   grant the application pool identity instead, e.g.:
   CREATE LOGIN [IIS APPPOOL\BirthMonthOneQuestion] FROM WINDOWS;
   USE BirthMonthOneQuestion; CREATE USER [IIS APPPOOL\BirthMonthOneQuestion] FOR LOGIN [IIS APPPOOL\BirthMonthOneQuestion];
   ALTER ROLE db_datareader ADD MEMBER [IIS APPPOOL\BirthMonthOneQuestion];
   ALTER ROLE db_datawriter ADD MEMBER [IIS APPPOOL\BirthMonthOneQuestion];
   GRANT UPDATE ON SEQUENCE::dbo.ParticipantCodeSeq TO [IIS APPPOOL\BirthMonthOneQuestion];
*/

PRINT N'BirthMonthOneQuestion database is ready.';
GO
