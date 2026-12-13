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
   4. Answers to the 50 statements (0..10) and to the open questions.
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
    ('Q01', 'B', 1, N'در شروع یک کار یا پروژهٔ تازه، ترجیح می‌دهم سریع وارد عمل شوم تا اینکه وقت زیادی صرف برنامه‌ریزی اولیه کنم.', NULL),
    ('Q02', 'B', 2, N'برای تحویل یک کار یا پروژه، آن‌قدر روی جزئیات و ایرادهای ریز وقت می‌گذارم که گاهی بیشتر از زمان معمول طول می‌کشد.', NULL),
    ('Q03', 'B', 3, N'در کار یا تحصیل، آزادی عمل و نداشتن ساعت و چارچوب ثابت برایم از داشتن نظم و برنامهٔ مشخص مهم‌تر است.', NULL),
    ('Q04', 'B', 4, N'در کارهای کوتاه و متنوع خیلی بهتر و پرانرژی‌تر عمل می‌کنم تا در پروژه‌های طولانی و پیوسته.', NULL),
    ('Q05', 'B', 5, N'اگر پول اضافه داشته باشم، خرج کردنش برای سفر و ماجراجویی برایم خیلی جذاب‌تر از پس‌انداز کردن یا خرید وسایل جدید است.', NULL),
    ('Q06', 'B', 6, N'در انجام کارها معمولاً به‌جای پیروی از روش‌های مرسوم و سنتی، ترجیح می‌دهم راه متفاوت و غیرمتعارف خودم را امتحان کنم.', NULL),
    ('Q07', 'B', 7, N'غم و شادی و حال‌وهوای عاطفی اطرافیان خیلی سریع به من سرایت می‌کند و روی روحیهٔ خودم اثر می‌گذارد.', NULL),
    ('Q08', 'B', 8, N'اگر از رفتار یا حرف کسی ناراحت شوم، ترجیح می‌دهم همان موقع رودررو و مستقیم به خودش بگویم تا اینکه سکوت کنم یا به روی خودم نیاورم.', NULL),
    ('Q09', 'B', 9, N'در معاشرت و جمع‌های دوستانه، بحث‌های فکری، فلسفی و صحبت دربارهٔ ایده‌های بزرگ برایم خیلی جذاب‌تر از گپ‌های روزمره است.', NULL),
    ('Q10', 'B', 10, N'در انتخاب بین چند گزینهٔ مناسب، معمولاً مدت زیادی جنبه‌های مختلف را سبک‌سنگین می‌کنم و دیر به تصمیم نهایی می‌رسم.', NULL),
    ('Q11', 'B', 11, N'در مسائل مالی ترجیح می‌دهم پولم را در امن‌ترین و کم‌نوسان‌ترین حالت ممکن نگه دارم، حتی اگر سودش خیلی کمتر از گزینه‌های دیگر باشد.', NULL),
    ('Q12', 'B', 12, N'برای اطمینان از دقت مطالعه سوالات، لطفاً به این گزینه دقیقاً عدد ۴ بدهید.', 4),
    ('Q13', 'B', 13, N'برای رسیدن به اهداف بلندمدت و پیشرفت شخصی، خیلی وقت‌ها تفریح و استراحت را به‌راحتی کنار می‌گذارم.', NULL),
    ('Q14', 'B', 14, N'وقتی دربارهٔ موضوعی به یک نظر یا تصمیم مشخص برسم، پای آن می‌ایستم و با اصرار یا فشار اطرافیان به‌سختی عوضش می‌کنم.', NULL),
    ('Q15', 'B', 15, N'در خرج کردن آن‌قدر صرفه‌جو هستم که بیشتر پولم را برای نیازهای واقعی و کاربردی کنار می‌گذارم، نه خریدهای تفننی.', NULL),
    ('Q16', 'B', 16, N'در مدیریت پول، به‌جای پایبندی به یک بودجهٔ دقیق و ازپیش‌تعیین‌شده، ترجیح می‌دهم بسته به شرایط و حال‌وهوای همان روز خرج کنم.', NULL),
    ('Q17', 'B', 17, N'حتی در صمیمی‌ترین روابط هم ترجیح می‌دهم بخش قابل‌توجهی از وقت و زندگی‌ام را جدا و مستقل از طرف مقابل بگذرانم.', NULL),
    ('Q18', 'B', 18, N'در کار یا درس، ترجیح می‌دهم با یک روال ثابت و پیش‌بینی‌پذیر پیش بروم تا اینکه مدام روش و برنامه‌ام عوض شود.', NULL),
    ('Q19', 'B', 19, N'در تصمیم‌های مهم کاری یا تحصیلی، به حس درونی و شهودم به‌اندازهٔ تحلیل منطقی اعتماد می‌کنم.', NULL),
    ('Q20', 'B', 20, N'در جمع‌هایی که بیشتر افرادش را نمی‌شناسم، معمولاً جزو اولین نفرهایی هستم که سر صحبت را باز می‌کنند.', NULL),
    ('Q21', 'B', 21, N'به‌جای خرج‌های مرسوم و تکراری، ترجیح می‌دهم پولم را صرف فناوری‌ها، ابزارها یا ایده‌های نوآورانه کنم.', NULL),
    ('Q22', 'B', 22, N'حتی در روابط نزدیک هم معمولاً احساساتم را خیلی کم و محدود به زبان می‌آورم.', NULL),
    ('Q23', 'B', 23, N'ترجیح می‌دهم وضعیت مالی، میزان پول و برنامه‌های مالی‌ام را حتی از نزدیکانم هم محرمانه نگه دارم.', NULL),
    ('Q24', 'B', 24, N'اگر دوست یا آشنایی نیاز مالی داشته باشد، معمولاً بدون حساب‌وکتاب دقیق دربارهٔ زمان یا نحوهٔ پس گرفتن، خیلی سریع به او کمک مالی می‌کنم.', NULL),
    ('Q25', 'B', 25, N'حتی برای خریدهای معمولی و روزمره هم معمولاً زمان زیادی صرف مقایسهٔ دقیق قیمت‌ها، ویژگی‌ها و بررسی جزئیات می‌کنم.', NULL),
    ('Q26', 'B', 26, N'دربارهٔ برنامه‌ها و هدف‌های مهمم ترجیح می‌دهم تقریباً با کسی حرف نزنم تا زمانی که کاملاً به نتیجه برسند.', NULL),
    ('Q27', 'B', 27, N'در خرید لباس یا وسایل شخصی، ترجیح می‌دهم کمتر بخرم ولی سراغ گزینه‌های برند، چشمگیر و سطح بالا بروم تا اینکه چیزهای معمولی و ساده بگیرم.', NULL),
    ('Q28', 'B', 28, N'برای جلوگیری از بحث و دلخوری در رابطه، اغلب از خواستهٔ خودم کوتاه می‌آیم تا آرامش حفظ شود.', NULL),
    ('Q29', 'B', 29, N'برای بررسی سلامت فنی فرم، لطفاً به این گزینه دقیقاً عدد ۸ بدهید.', 8),
    ('Q30', 'B', 30, N'در کارهای گروهی ترجیح می‌دهم نقش هدایت‌کننده و تصمیم‌گیرندهٔ اصلی را بر عهده داشته باشم.', NULL),
    ('Q31', 'B', 31, N'اگر کسی خط قرمزم را در یک رابطه رد کند، ترجیح می‌دهم آن رابطه را برای همیشه ببندم تا اینکه فرصت دوباره بدهم.', NULL),
    ('Q32', 'B', 32, N'در تصمیم‌های بزرگ زندگی (مثل انتخاب شهر تحصیل یا کار)، نزدیک ماندن به خانواده برایم از استقلال و فرصت‌های دور از خانه مهم‌تر است.', NULL),
    ('Q33', 'B', 33, N'وقتی بین یک انتخاب مالی کم‌ریسک و مطمئن و یک انتخاب پرریسک با سود بالا حق انتخاب داشته باشم، معمولاً سراغ گزینهٔ پرریسک‌تر می‌روم.', NULL),
    ('Q34', 'B', 34, N'در کارهای خلاقانه و آزاد که جای تخیل و ذوق شخصی دارد، خیلی بهتر از کارهای عددی و چارچوب‌دار عمل می‌کنم.', NULL),
    ('Q35', 'B', 35, N'وقتی چیزی می‌خرم یا محیطی را می‌چینم، تناسب رنگ‌ها، زیبایی بصری و هارمونی ظاهری برایم از خیلی معیارهای دیگر مهم‌تر است.', NULL),
    ('Q36', 'B', 36, N'در صحبت‌ها، نوشته‌ها یا کارهای اطرافیان، چشمم خیلی سریع به اشتباه‌ها و ناهماهنگی‌های ریز می‌افتد، حتی وقتی بقیه متوجه‌شان نمی‌شوند.', NULL),
    ('Q37', 'B', 37, N'در خرج‌های روزمره، حاضرم برای راحتی بیشتر و کیفیت بهترِ زندگی روزمره پول بیشتری بدهم تا اینکه با گزینه‌های ساده‌تر و ارزان‌تر قناعت کنم.', NULL),
    ('Q38', 'B', 38, N'در جمع‌ها وقتی فضا را دست می‌گیرم و توجه بقیه به حرف‌ها یا حضورم جلب می‌شود، احساس راحتی و انرژی می‌کنم.', NULL),
    ('Q39', 'B', 39, N'در تصمیم‌های شخصی و انتخاب‌های مهم، نظر و تأیید اطرافیان برایم آن‌قدر وزن دارد که به‌سختی برخلاف نظر آن‌ها عمل می‌کنم.', NULL),
    ('Q40', 'B', 40, N'خیلی وقت‌ها در طول روز، در خیال‌پردازی‌ها و تصویرسازی‌های ذهنی خودم غرق می‌شوم.', NULL),
    ('Q41', 'B', 41, N'فضای رقابتی و تلاش برای نفر اول شدن، انگیزهٔ من را خیلی بیشتر از کارهای بدون رقابت بالا می‌برد.', NULL),
    ('Q42', 'B', 42, N'در برنامه‌ریزی برای آینده، معمولاً اول بدترین سناریوها و موانع احتمالی را بررسی می‌کنم تا اینکه روی خوش‌بینی حساب کنم.', NULL),
    ('Q43', 'B', 43, N'برای من تحسین و دیده‌شدنِ کارم در جمع خیلی رضایت‌بخش‌تر از این است که در سکوت و پشت صحنه فقط به نتیجهٔ کارم افتخار کنم.', NULL),
    ('Q44', 'B', 44, N'تصمیم‌ها و انتخاب‌هایم در زندگی اغلب آن‌قدر غیرمنتظره است که حتی نزدیک‌ترین اطرافیانم هم به‌سختی می‌توانند قدم بعدی‌ام را حدس بزنند.', NULL),
    ('Q45', 'B', 45, N'نگه داشتن یادگاری‌ها، عکس‌ها و وسایل قدیمی برایم آن‌قدر مهم است که به‌سختی می‌توانم از آن‌ها دل بکنم.', NULL),
    ('Q46', 'B', 46, N'در روابط و دوستی‌ها، به‌جای ارتباط‌های میانه‌رو، معمولاً یا کاملاً نزدیک و صمیمی می‌شوم یا کاملاً فاصله می‌گیرم.', NULL),
    ('Q47', 'B', 47, N'معمولاً به‌جای تمرکز عمیق و طولانی روی یک موضوع واحد، ترجیح می‌دهم هم‌زمان دربارهٔ چند موضوع کاملاً متفاوت یاد بگیرم.', NULL),
    ('Q48', 'B', 48, N'برای اینکه بتوانم راحت تمرکز کنم، باید میز کار، وسایل و محیط اطرافم کاملاً مرتب و سر جای خودش باشد.', NULL),
    ('Q49', 'B', 49, N'در موقعیت‌های نامعلوم، بیشتر روی خوب پیش رفتن اوضاع حساب می‌کنم تا اینکه از قبل خودم را برای احتمال شکست آماده کنم.', NULL),
    ('Q50', 'B', 50, N'در برخورد با ایده‌ها و برنامه‌ها، چیزهایی که نتیجهٔ ملموس و کاربردی دارند برایم خیلی جذاب‌تر از بحث‌های تئوری و انتزاعی‌اند.', NULL),
    ('O1', 'C', 101, N'آخرین باری که با یک دوست، هم‌کلاسی یا همکار سر موضوعی جدی اختلاف نظر داشتید، دقیقاً چه کردید و ماجرا چطور تمام شد؟ (۲ تا ۴ جمله)', NULL),
    ('O2', 'C', 102, N'اگر یک‌باره مبلغی برابر چند ماه هزینه‌های معمولتان (یا سه ماه درآمد) به دستتان برسد، با آن دقیقاً چه می‌کنید و چرا؟ (۲ تا ۴ جمله)', NULL),
    ('O3', 'C', 103, N'یک دوست یا هم‌تیمی نزدیک، شما را با سه کلمه چطور توصیف می‌کند؟ یک ضعف شما را هم از زبان او بنویسید.', NULL)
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
-- sheet 3 of the Excel workbook (Q01..Q50, O1..O3). No birth data.
CREATE OR ALTER VIEW dbo.vw_CompletedResponses
AS
SELECT
    p.PublicCode,
    p.SubmittedAtUtc,
    DATEDIFF(SECOND, p.StartedAtUtc, p.SubmittedAtUtc) AS DurationSec,
    a.[Q01], a.[Q02], a.[Q03], a.[Q04], a.[Q05], a.[Q06], a.[Q07], a.[Q08], a.[Q09], a.[Q10],
    a.[Q11], a.[Q12], a.[Q13], a.[Q14], a.[Q15], a.[Q16], a.[Q17], a.[Q18], a.[Q19], a.[Q20],
    a.[Q21], a.[Q22], a.[Q23], a.[Q24], a.[Q25], a.[Q26], a.[Q27], a.[Q28], a.[Q29], a.[Q30],
    a.[Q31], a.[Q32], a.[Q33], a.[Q34], a.[Q35], a.[Q36], a.[Q37], a.[Q38], a.[Q39], a.[Q40],
    a.[Q41], a.[Q42], a.[Q43], a.[Q44], a.[Q45], a.[Q46], a.[Q47], a.[Q48], a.[Q49], a.[Q50],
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
     [Q31], [Q32], [Q33], [Q34], [Q35], [Q36], [Q37], [Q38], [Q39], [Q40],
     [Q41], [Q42], [Q43], [Q44], [Q45], [Q46], [Q47], [Q48], [Q49], [Q50])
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
