/* =====================================================================
   BirthMonthStudy — SQL Server database script
   Double-blind birth-month study: schema + question seed + views.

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

IF DB_ID(N'BirthMonthStudy') IS NULL
    CREATE DATABASE BirthMonthStudy COLLATE Persian_100_CI_AI;
GO

USE BirthMonthStudy;
GO

/* ---------------------------------------------------------------------
   1. Questions: the 38 rated statements (section B) and 3 open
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
        ExpectedValue  TINYINT         NULL,   -- only for the two attention-check statements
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
   4. Answers to the 38 statements (0..10) and to the open questions.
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
    ('Q01', 'B', 1, N'در شروع پروژه‌ها و ایده‌های تازه معمولاً پیش‌قدم می‌شوم و ترجیح می‌دهم سریع وارد عمل شوم تا اینکه مدت‌ها درگیر برنامه‌ریزی و انتظار بمانم.', NULL),
    ('Q02', 'B', 2, N'قبل از تحویل هر کاری، جزئیات و ایرادهای ریز آن را بارها چک می‌کنم؛ از کار سرسری به‌شدت کلافه می‌شوم و استاندارد سخت‌گیرانه‌ای برای خودم و همکارانم دارم.', NULL),
    ('Q03', 'B', 3, N'محیط‌های کاری خشک، ساعت‌زنی دقیق و چارچوب‌های محدودکننده خفه‌ام می‌کند؛ در کارهایی که آزادی عمل، سفر، تنوع و چشم‌انداز بزرگ دارند بسیار پرانرژی و خوش‌بینم.', NULL),
    ('Q04', 'B', 4, N'عاشق کارهای متنوع و یادگیری هم‌زمان چند مهارت هستم، اما اگر پروژه‌ای طولانی و تکراری شود به‌سرعت بی‌قرار می‌شوم و توجهم به کارهای جدیدتر کشیده می‌شود.', NULL),
    ('Q05', 'B', 5, N'پول را بیشتر وسیله‌ای برای تجربه کردن، سفر، یادگیری و آزادی می‌بینم تا صرفاً انباشتن؛ گاهی از روی خوش‌بینی یا هیجان لحظه‌ای بدون حساب‌وکتاب وسواسی خرج یا ریسک می‌کنم.', NULL),
    ('Q06', 'B', 6, N'دوست دارم روش‌های سنتی و تکراری را به چالش بکشم و راه‌حل‌های متفاوت و مستقل پیدا کنم؛ دستور گرفتن‌های کلیشه‌ای و بدون منطق را اصلاً تحمل نمی‌کنم.', NULL),
    ('Q07', 'B', 7, N'خیلی سریع با غم و شادی دیگران همدلی می‌کنم و تحت تاثیر حال‌وهوای اطرافیان قرار می‌گیرم؛ «نه گفتن» به خواسته دیگران برایم سخت است و در فشارهای شدید روحی، ترجیح می‌دهم در دنیای ذهنی خودم پناه بگیرم.', NULL),
    ('Q08', 'B', 8, N'در بحث‌ها و اختلاف‌های روزمره حرفم را خیلی رک و مستقیم می‌زنم؛ اگر کسی بی‌حوصله‌ام کند یا در رقابت کم بیاورم، واکنشم سریع و تند است ولی معمولاً زود هم فروکش می‌کند.', NULL),
    ('Q09', 'B', 9, N'در جمع‌ها اهل شوخی، بحث‌های فکری و انرژی مثبتم، اما اگر رابطه‌ای حس محدودیت و کنترل ایجاد کند کلافه می‌شوم و گاهی حرف‌هایم را آن‌قدر بی‌پرده می‌زنم که ناخواسته باعث دلخوری می‌شود.', NULL),
    ('Q10', 'B', 10, N'در محیط کار نقش میانجی و هماهنگ‌کننده را خوب بازی می‌کنم، اما وقتی باید تصمیم سختی بگیرم که ممکن است یک طرف ناراضی شود، مدت زیادی مردد می‌مانم.', NULL),
    ('Q11', 'B', 11, N'انگیزه اصلی من از پس‌انداز و مدیریت مالی، ایجاد امنیت برای خانواده و آینده است و برای خرج کردن روی ریسک‌های پرنوسان بسیار محتاط و محافظه‌کارم.', NULL),
    ('Q12', 'B', 12, N'برای اطمینان از دقت مطالعه سوالات، لطفاً به این گزینه دقیقاً عدد ۴ بدهید.', 4),
    ('Q13', 'B', 13, N'پیشرفت شغلی، انضباط شخصی و به سرانجام رساندن مسئولیت‌ها بخش اصلی هویت من است و اغلب آن‌قدر درگیر کار و اهداف بلندمدت می‌شوم که تفریح و استراحت در اولویت دوم قرار می‌گیرد.', NULL),
    ('Q14', 'B', 14, N'در روابطم بسیار وفادار و پایدارم، اما اگر طرف مقابل بخواهد با فشار یا عجله نظرم یا عادت‌هایم را تغییر دهد، به‌شدت مقاومت می‌کنم و پای حرفم می‌ایستم.', NULL),
    ('Q15', 'B', 15, N'بسیار صرفه‌جو و حسابگر هستم؛ از خرج‌های نمایشی یا بی‌هدف بدم می‌آید و نسبت به وعده‌های سود سریع یا پیشنهادهای مالی دیگران معمولاً محتاط و بدبینم.', NULL),
    ('Q16', 'B', 16, N'الگوی خرج کردن و پس‌اندازم خیلی ثابت نیست؛ گاهی با هیجان برای یک تجربه، ابزار یا ایده تازه خرج می‌کنم و به‌سختی پایبند یک بودجه‌بندی خشک و یکنواخت می‌مانم.', NULL),
    ('Q17', 'B', 17, N'دغدغه مسائل انسانی و اجتماعی دارم و با آدم‌های متفاوت راحت ارتباط می‌گیرم، اما در روابط نزدیک عاطفی معمولاً فضای شخصی و فاصله مشخصی نگه می‌دارم و تصمیم‌هایم گاهی دیگران را غافلگیر می‌کند.', NULL),
    ('Q18', 'B', 18, N'کار کردن در یک محیط باثبات با روند مشخص و پیش‌بینی‌پذیر را به تغییرهای مداوم ترجیح می‌دهم و وقتی روی یک روش مطمئن قفل شوم، خیلی سخت آن را عوض می‌کنم.', NULL),
    ('Q19', 'B', 19, N'در محیط کار به امنیت شغلی و فضای صمیمی اهمیت زیادی می‌دهم؛ در تصمیم‌های مهم علاوه بر منطق، روی حس درونی‌ام حساب می‌کنم و از ریسک‌های بی‌گدار دوری می‌کنم.', NULL),
    ('Q20', 'B', 20, N'در جمع‌های تازه خیلی سریع سر صحبت را باز می‌کنم و معاشرتی هستم، اما حال‌وهوا و علاقه‌ام به ادامه یک رابطه یا برنامه ممکن است خیلی سریع عوض شود.', NULL),
    ('Q21', 'B', 21, N'نگاه غیرمتعارفی به پول و سبک زندگی دارم؛ برای من استقلال شخصی و سرمایه‌گذاری روی ایده‌ها یا فناوری‌های جدید جذاب‌تر از تقلید کردن از الگوهای مالی رایج جامعه است.', NULL),
    ('Q22', 'B', 22, N'در روابطم مسئولیت‌پذیر و قابل تکیه‌ام، اما در ابراز احساسات خیلی گرم و هیجانی نیستم و ممکن است از نگاه اطرافیان کمی جدی، خشک یا سخت‌گیر به نظر برسم.', NULL),
    ('Q23', 'B', 23, N'مسائل مالی، دارایی و برنامه‌های سرمایه‌گذاری‌ام را کاملاً محرمانه نگه می‌دارم و در معاملات مالی به‌جای اعتماد سریع، دنبال شناخت عمق ماجرا و حفظ اهرم کنترل هستم.', NULL),
    ('Q24', 'B', 24, N'مدیریت خشک و دقیق حساب‌وکتاب مالی نقطه قوت من نیست؛ گاهی از روی دلسوزی، احساسات لحظه‌ای یا رودربایستی با دیگران خرج می‌کنم یا پول قرض می‌دهم و بعداً به زحمت می‌افتم.', NULL),
    ('Q25', 'B', 25, N'در خرید و مسائل مالی اهل مقایسه دقیق، حساب‌وکتاب جزءبه‌جزء و خواندن جزئیات هستم و بابت اشتباه‌های مالی یا هزینه‌های پیش‌بینی‌نشده زود نگران می‌شوم.', NULL),
    ('Q26', 'B', 26, N'وقتی روی یک هدف متمرکز می‌شوم با اراده و پیگیری شدید تا تهش می‌روم؛ ترجیح می‌دهم اوضاع و اطلاعات مهم کار زیر نظر و کنترل خودم باشد و خیلی کم درباره برنامه‌هایم با بقیه حرف می‌زنم.', NULL),
    ('Q27', 'B', 27, N'در خرج کردن برای خانواده، دوستان و حفظ ظاهر و پرستیژ خودم دست‌ودلبازم و معمولاً کیفیت و برند چشمگیر را به گزینه‌های ارزان و معمولی ترجیح می‌دهم.', NULL),
    ('Q28', 'B', 28, N'ادب، انصاف و حفظ آرامش رابطه برایم خیلی مهم است؛ از بحث و درگیری مستقیم فراری‌ام و گاهی برای دلخور نشدن دیگران و حفظ نظر مثبت آن‌ها، از خواسته خودم کوتاه می‌آیم.', NULL),
    ('Q29', 'B', 29, N'برای بررسی سلامت فنی فرم، لطفاً به این گزینه دقیقاً عدد ۸ بدهید.', 8),
    ('Q30', 'B', 30, N'در کارهای تیمی ترجیح می‌دهم نقش هدایت‌کننده و تصمیم‌گیرنده را داشته باشم و اگر زحمت و جایگاهم به اندازه کافی دیده و تحسین نشود، انگیزه‌ام به‌شدت افت می‌کند.', NULL),
    ('Q31', 'B', 31, N'اهل معاشرت‌های سطحی نیستم و به تعداد کمی واقعاً اعتماد می‌کنم؛ در روابطم وفادار و عمیقم، اما اگر کسی به اعتمادم خیانت کند یا خط قرمزم را رد کند، به‌سختی می‌بخشم و فراموش می‌کنم.', NULL),
    ('Q32', 'B', 32, N'خانواده، دوستان قدیمی و خاطرات گذشته برایم خط قرمز و اولویت‌اند؛ در برخورد اول کمی محتاط و کم‌رو هستم و یک بی‌توجهی یا لحن سرد از سمت نزدیکان به‌سرعت دلم را می‌شکند.', NULL),
    ('Q33', 'B', 33, N'در تصمیم‌های مالی و خریدهای مهم معمولاً سریع و با جسارت تصمیم می‌گیرم و اگر فرصتی ببینم، ریسک کردن را به صبر طولانی ترجیح می‌دهم.', NULL),
    ('Q34', 'B', 34, N'در کارهای خلاقانه، هنری یا مرتبط با کمک به دیگران بهترین عملکرد را دارم، اما نظم اداری خشک و برنامه‌ریزی سفت‌وسخت برایم فرساینده است و گاهی کارهای سخت را به تعویق می‌اندازم.', NULL),
    ('Q35', 'B', 35, N'در خریدها به زیبایی، هماهنگی ظاهری و سلیقه اهمیت زیادی می‌دهم؛ هنگام انتخاب بین چند گزینه مالی یا خرید مهم، معمولاً مشورت می‌گیرم و به‌راحتی به جمع‌بندی قطعی نمی‌رسم.', NULL),
    ('Q36', 'B', 36, N'مراقبت و کمک عملی به نزدیکان را مهم‌ترین نشانه علاقه می‌دانم، اما گاهی به خاطر دقت زیاد، ریزبینی و تذکر دادن ایرادها، اطرافیانم احساس می‌کنند زیادی نقاد یا سخت‌گیرم.', NULL),
    ('Q37', 'B', 37, N'داشتن پس‌انداز مطمئن، دارایی ملموس و حفظ سطح رفاه و کیفیت زندگی روزمره (خوراک، مسکن و آسایش) برایم اولویت بسیار بالایی دارد.', NULL),
    ('Q38', 'B', 38, N'در جمع‌ها دوست دارم مرکز توجه و گرمابخش فضا باشم؛ برای عزیزترین آدم‌های زندگی‌ام سنگ تمام می‌گذارم، اما اگر کسی در جمع از من انتقاد کند یا غرورم را خدشه‌دار کند، خیلی سخت کنار می‌آیم.', NULL),
    ('O1', 'C', 101, N'آخرین باری که با یک همکار یا دوست سر موضوعی جدی اختلاف نظر داشتید، دقیقاً چه کردید و ماجرا چطور تمام شد؟ (۲ تا ۴ جمله)', NULL),
    ('O2', 'C', 102, N'اگر یک‌باره مبلغی برابر سه ماه درآمدتان به دستتان برسد، با آن دقیقاً چه می‌کنید و چرا؟ (۲ تا ۴ جمله)', NULL),
    ('O3', 'C', 103, N'یک دوست یا همکار نزدیک، شما را با سه کلمه چطور توصیف می‌کند؟ یک ضعف شما را هم از زبان او بنویسید.', NULL)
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
    VALUES (source.QuestionCode, source.Section, source.SortOrder, source.QuestionText, source.ExpectedValue, 1);
GO

/* ---------------------------------------------------------------------
   8. Views for SSMS (the application does not need them).
   --------------------------------------------------------------------- */

-- One row per completed participant, columns in the same order as
-- sheet 3 of the Excel workbook (Q01..Q38, O1..O3). No birth data.
CREATE OR ALTER VIEW dbo.vw_CompletedResponses
AS
SELECT
    p.PublicCode,
    p.SubmittedAtUtc,
    DATEDIFF(SECOND, p.StartedAtUtc, p.SubmittedAtUtc) AS DurationSec,
    a.[Q01], a.[Q02], a.[Q03], a.[Q04], a.[Q05], a.[Q06], a.[Q07], a.[Q08], a.[Q09], a.[Q10],
    a.[Q11], a.[Q12], a.[Q13], a.[Q14], a.[Q15], a.[Q16], a.[Q17], a.[Q18], a.[Q19], a.[Q20],
    a.[Q21], a.[Q22], a.[Q23], a.[Q24], a.[Q25], a.[Q26], a.[Q27], a.[Q28], a.[Q29], a.[Q30],
    a.[Q31], a.[Q32], a.[Q33], a.[Q34], a.[Q35], a.[Q36], a.[Q37], a.[Q38],
    o.[O1], o.[O2], o.[O3]
FROM dbo.Participants AS p
JOIN
(
    SELECT ParticipantId, QuestionCode, Value FROM dbo.Answers
) AS src
PIVOT
(
    MAX(Value) FOR QuestionCode IN
    ([Q01], [Q02], [Q03], [Q04], [Q05], [Q06], [Q07], [Q08], [Q09], [Q10],
     [Q11], [Q12], [Q13], [Q14], [Q15], [Q16], [Q17], [Q18], [Q19], [Q20],
     [Q21], [Q22], [Q23], [Q24], [Q25], [Q26], [Q27], [Q28], [Q29], [Q30],
     [Q31], [Q32], [Q33], [Q34], [Q35], [Q36], [Q37], [Q38])
) AS a ON a.ParticipantId = p.ParticipantId
LEFT JOIN
(
    SELECT ParticipantId, QuestionCode, AnswerText FROM dbo.OpenAnswers
) AS osrc
PIVOT
(
    MAX(AnswerText) FOR QuestionCode IN ([O1], [O2], [O3])
) AS o ON o.ParticipantId = p.ParticipantId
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
CREATE LOGIN BirthMonthStudyApp WITH PASSWORD = N'CHANGE-ME-Strong#Password1', CHECK_POLICY = ON;
GO
USE BirthMonthStudy;
CREATE USER BirthMonthStudyApp FOR LOGIN BirthMonthStudyApp;
ALTER ROLE db_datareader ADD MEMBER BirthMonthStudyApp;
ALTER ROLE db_datawriter ADD MEMBER BirthMonthStudyApp;
GRANT UPDATE ON SEQUENCE::dbo.ParticipantCodeSeq TO BirthMonthStudyApp;
GO
*/

/* If the web app runs under IIS with Windows authentication to SQL Server,
   grant the application pool identity instead, e.g.:
   CREATE LOGIN [IIS APPPOOL\BirthMonthStudy] FROM WINDOWS;
   USE BirthMonthStudy; CREATE USER [IIS APPPOOL\BirthMonthStudy] FOR LOGIN [IIS APPPOOL\BirthMonthStudy];
   ALTER ROLE db_datareader ADD MEMBER [IIS APPPOOL\BirthMonthStudy];
   ALTER ROLE db_datawriter ADD MEMBER [IIS APPPOOL\BirthMonthStudy];
   GRANT UPDATE ON SEQUENCE::dbo.ParticipantCodeSeq TO [IIS APPPOOL\BirthMonthStudy];
*/

PRINT N'BirthMonthStudy database is ready.';
GO
