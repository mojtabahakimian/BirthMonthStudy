using BirthMonthStudy.Web.Data;
using BirthMonthStudy.Web.Models;
using BirthMonthStudy.Web.Services;
using Microsoft.Extensions.Options;

namespace BirthMonthStudy.Web.Endpoints;

public static class ParticipantEndpoints
{
    public const int MaxOpenAnswerLength = 2000;
    public const int MinOpenAnswerLength = 10;

    public static void MapParticipantEndpoints(this WebApplication app)
    {
        var api = app.MapGroup("/api");

        // Public settings for the survey page.
        api.MapGet("/config", (IOptionsMonitor<StudyOptions> opt, PublicKeyInfo key) =>
        {
            var o = opt.CurrentValue;
            return Results.Ok(new
            {
                isOpen = o.IsAcceptingNow(DateTime.UtcNow) && key.IsValid,
                variant = o.IsOneQuestion ? "one" : "main",
                requireInviteToken = o.RequireInviteToken,
                publicKeyPem = key.IsValid ? key.Pem : "",
                keyFingerprint = key.Fingerprint,
                minOpenAnswerLength = MinOpenAnswerLength,
                maxOpenAnswerLength = MaxOpenAnswerLength,
            });
        });

        api.MapPost("/start", async (StartRequest req, HttpContext http, IStudyStore store,
                                     IOptionsMonitor<StudyOptions> opt, PublicKeyInfo key, CancellationToken ct) =>
        {
            var o = opt.CurrentValue;
            if (!o.IsAcceptingNow(DateTime.UtcNow) || !key.IsValid)
                return Results.Json(new ApiError("closed", "این پژوهش در حال حاضر پاسخ نمی‌پذیرد."), statusCode: 403);

            string? tokenHash = null;
            if (o.RequireInviteToken)
            {
                var token = req.Token?.Trim();
                if (string.IsNullOrEmpty(token) || token.Length > 100)
                    return Results.Json(new ApiError("token_required", "برای شرکت در این پژوهش به لینک دعوت شخصی نیاز دارید."), statusCode: 403);
                tokenHash = Hashing.Sha256Hex(token);
            }

            var questions = await store.GetActiveQuestionsAsync(ct);
            QuestionOrder NewOrder() => new(
                Randomizer.Shuffle(questions.Where(q => q.Section == 'B').Select(q => q.Code)),
                Randomizer.Shuffle(questions.Where(q => q.Section == 'C').Select(q => q.Code)));

            var outcome = await store.StartAsync(tokenHash, NewOrder, Ip.Hash(http, o), http.Request.Headers.UserAgent.ToString(), ct);
            switch (outcome.Status)
            {
                case StartStatus.InvalidToken:
                    return Results.Json(new ApiError("token_invalid", "این لینک دعوت معتبر نیست."), statusCode: 403);
                case StartStatus.TokenAlreadyUsed:
                    return Results.Json(new ApiError("token_used", "با این لینک قبلاً پرسش‌نامه تکمیل شده است. از شرکت شما سپاسگزاریم."), statusCode: 409);
            }

            var byCode = questions.ToDictionary(q => q.Code);
            var order = outcome.Order!;
            return Results.Ok(new StartResponse(
                outcome.SessionId,
                outcome.Status == StartStatus.Resumed,
                order.S.Where(byCode.ContainsKey).Select(c => new QuestionDto(c, byCode[c].Text)).ToList(),
                order.O.Where(byCode.ContainsKey).Select(c => new QuestionDto(c, byCode[c].Text)).ToList()));
        }).RequireRateLimiting("start");

        api.MapPost("/submit", async (SubmitRequest req, IStudyStore store, PublicKeyInfo key,
                                      IOptionsMonitor<StudyOptions> opt, CancellationToken ct) =>
        {
            var o = opt.CurrentValue;
            if (!o.IsAcceptingNow(DateTime.UtcNow) || !key.IsValid)
                return Results.Json(new ApiError("closed", "این پژوهش در حال حاضر پاسخ نمی‌پذیرد."), statusCode: 403);

            var session = await store.GetSessionAsync(req.SessionId, ct);
            if (session is null)
                return Results.Json(new ApiError("session_not_found", "جلسه پیدا نشد. لطفاً دوباره از لینک اصلی وارد شوید."), statusCode: 404);
            if (o.RequireInviteToken && session.TokenHash is null)
                return Results.Json(new ApiError("token_required", "لطفاً از لینک دعوت شخصی وارد شوید."), statusCode: 403);
            if (session.Status != "Started")
                return Results.Json(new ApiError("already_completed", "این پرسش‌نامه قبلاً ثبت شده است."), statusCode: 409);

            var error = Validate(req, session.Order, key, out var data);
            if (error is not null)
                return Results.Json(new ApiError("invalid", error), statusCode: 400);

            var outcome = await store.CompleteAsync(session, data!, ct);
            return outcome.Status switch
            {
                CompleteStatus.Completed => Results.Ok(new { ok = true }),
                CompleteStatus.TokenAlreadyUsed => Results.Json(new ApiError("token_used", "با این لینک قبلاً پرسش‌نامه تکمیل شده است."), statusCode: 409),
                _ => Results.Json(new ApiError("already_completed", "این پرسش‌نامه قبلاً ثبت شده است."), statusCode: 409),
            };
        }).RequireRateLimiting("submit");
    }

    /// <summary>Server-side checks: every statement answered 0..10, every open question answered, ciphertext well-formed.</summary>
    internal static string? Validate(SubmitRequest req, QuestionOrder order, PublicKeyInfo key, out CompletionData? data)
    {
        data = null;
        var answers = req.Answers ?? new Dictionary<string, int>();
        var opens = req.OpenAnswers ?? new Dictionary<string, string>();

        if (answers.Count != order.S.Count || order.S.Any(c => !answers.ContainsKey(c)))
            return "پاسخ همهٔ جمله‌ها لازم است.";
        if (answers.Values.Any(v => v is < 0 or > 10))
            return "امتیاز هر جمله باید بین ۰ تا ۱۰ باشد.";

        if (opens.Count != order.O.Count || order.O.Any(c => !opens.ContainsKey(c)))
            return "پاسخ همهٔ سؤال‌های تشریحی لازم است.";
        foreach (var text in opens.Values)
        {
            var len = (text ?? "").Trim().Length;
            if (len < MinOpenAnswerLength) return "پاسخ سؤال‌های تشریحی کوتاه‌تر از حد لازم است.";
            if ((text ?? "").Length > MaxOpenAnswerLength) return "پاسخ سؤال‌های تشریحی بیش از حد طولانی است.";
        }

        if (string.IsNullOrWhiteSpace(req.EncryptedProfile))
            return "بخش اطلاعات پایه ارسال نشده است.";
        try
        {
            var bytes = Convert.FromBase64String(req.EncryptedProfile);
            if (bytes.Length != key.CiphertextBytes || Convert.ToBase64String(bytes) != req.EncryptedProfile)
                return "بخش اطلاعات پایه معتبر نیست.";
        }
        catch (FormatException)
        {
            return "بخش اطلاعات پایه معتبر نیست.";
        }

        var duration = req.ClientDurationSec is >= 0 and < 86400 ? req.ClientDurationSec : null;
        data = new CompletionData(
            order.S.Select((c, i) => new AnswerItem(c, answers[c], i + 1)).ToList(),
            order.O.Select((c, i) => new OpenAnswerItem(c, opens[c], i + 1)).ToList(),
            req.EncryptedProfile,
            duration);
        return null;
    }
}

public static class Ip
{
    /// <summary>Salted hash of the client IP. Raw IPs are never stored.</summary>
    public static string? Hash(HttpContext http, StudyOptions o)
    {
        var ip = http.Connection.RemoteIpAddress?.ToString();
        if (string.IsNullOrEmpty(ip)) return null;
        return Hashing.Sha256Hex((o.IpHashSalt ?? "") + "|" + ip);
    }
}
