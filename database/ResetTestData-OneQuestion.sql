/* ============================================================================
   BirthMonthOneQuestion (one-question study) - remove pilot/test participants before the real study.
   Run ONLY before the real links are sent out.
   Deletes: all participants, their answers, and the invite links they used.
   Keeps:   unused invite links, questions, and the audit log.
   Participant codes restart from P01.
   ========================================================================== */
USE BirthMonthOneQuestion;
GO
SET QUOTED_IDENTIFIER ON;   -- required: Participants has filtered indexes
SET XACT_ABORT ON;
SET NOCOUNT ON;

BEGIN TRANSACTION;

    IF (SELECT COUNT(*) FROM dbo.Participants) > 10
        THROW 50001, 'More than 10 participants: this looks like real study data. Nothing was deleted.', 1;

    DECLARE @tokens TABLE (TokenHash CHAR(64) PRIMARY KEY);
    INSERT INTO @tokens SELECT DISTINCT TokenHash FROM dbo.Participants WHERE TokenHash IS NOT NULL;

    DELETE FROM dbo.Answers;
    DELETE FROM dbo.OpenAnswers;
    DELETE FROM dbo.Participants;
    DELETE t FROM dbo.InviteTokens t JOIN @tokens x ON x.TokenHash = t.TokenHash;

    ALTER SEQUENCE dbo.ParticipantCodeSeq RESTART WITH 1;

COMMIT;
GO
