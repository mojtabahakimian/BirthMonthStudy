using BirthMonthStudy.Web.Data;
using BirthMonthStudy.Web.Models;
using BirthMonthStudy.Web.Services;
using Microsoft.Extensions.Options;

namespace BirthMonthStudy.Web.Endpoints;

/// <summary>
/// Endpoints for the third party (the neutral supervisor). Protected by the X-Admin-Key header.
/// </summary>
public static class AdminEndpoints
{
    public static void MapAdminEndpoints(this WebApplication app)
    {
        var admin = app.MapGroup("/api/admin")
                       .AddEndpointFilter(RequireAdminKey)
                       .RequireRateLimiting("admin");

        admin.MapGet("/stats", async (IStudyStore store, IOptionsMonitor<StudyOptions> opt, PublicKeyInfo key, CancellationToken ct) =>
        {
            var o = opt.CurrentValue;
            var s = await store.GetStatsAsync(ct);
            return Results.Ok(new
            {
                s.InProgress,
                s.Completed,
                s.TokensIssued,
                s.TokensUsed,
                isOpen = o.IsAcceptingNow(DateTime.UtcNow) && key.IsValid,
                o.RequireInviteToken,
                o.CloseAtUtc,
                o.Storage,
                keyFingerprint = key.Fingerprint,
                keyError = key.Error,
            });
        });

        admin.MapPost("/tokens", async (TokenUploadRequest req, HttpContext http, IStudyStore store,
                                        IOptionsMonitor<StudyOptions> opt, CancellationToken ct) =>
        {
            var hashes = (req.Hashes ?? new List<string>())
                .Select(h => h.Trim().ToLowerInvariant())
                .Where(h => h.Length > 0)
                .Distinct()
                .ToList();
            if (hashes.Count == 0 || hashes.Count > 5000)
                return Results.BadRequest(new ApiError("invalid", "بین ۱ تا ۵۰۰۰ هش لازم است."));
            if (hashes.Any(h => !Hashing.IsSha256Hex(h)))
                return Results.BadRequest(new ApiError("invalid", "هر خط باید یک هش ۶۴ کاراکتری SHA-256 باشد."));

            var added = await store.AddTokenHashesAsync(hashes, ct);
            await store.LogAsync("tokens_added", $"received={hashes.Count}; added={added}", Ip.Hash(http, opt.CurrentValue), ct);
            return Results.Ok(new { received = hashes.Count, added });
        });

        admin.MapGet("/export/full.csv", async (HttpContext http, IStudyStore store, IOptionsMonitor<StudyOptions> opt, CancellationToken ct) =>
        {
            var rows = await store.GetCompletedAsync(ct);
            var questions = await store.GetActiveQuestionsAsync(ct);
            await store.LogAsync("export_full", $"rows={rows.Count}", Ip.Hash(http, opt.CurrentValue), ct);
            return Results.File(Exports.Full(rows, questions), "text/csv; charset=utf-8", $"full-export-{DateTime.UtcNow:yyyyMMdd-HHmm}.csv");
        });

        admin.MapGet("/export/responses.csv", async (HttpContext http, IStudyStore store, IOptionsMonitor<StudyOptions> opt, CancellationToken ct) =>
        {
            var rows = await store.GetCompletedAsync(ct);
            var questions = await store.GetActiveQuestionsAsync(ct);
            await store.LogAsync("export_responses", $"rows={rows.Count}", Ip.Hash(http, opt.CurrentValue), ct);
            return Results.File(Exports.Responses(rows, questions), "text/csv; charset=utf-8", $"responses-{DateTime.UtcNow:yyyyMMdd-HHmm}.csv");
        });
    }

    private static async ValueTask<object?> RequireAdminKey(EndpointFilterInvocationContext ctx, EndpointFilterDelegate next)
    {
        var http = ctx.HttpContext;
        var configured = http.RequestServices.GetRequiredService<IOptionsMonitor<StudyOptions>>().CurrentValue.AdminKey;
        if (string.IsNullOrWhiteSpace(configured) || configured.Length < 12)
            return Results.Json(new ApiError("admin_disabled", "Study:AdminKey تنظیم نشده یا کوتاه‌تر از ۱۲ کاراکتر است."), statusCode: 503);

        var supplied = http.Request.Headers["X-Admin-Key"].ToString();
        if (string.IsNullOrEmpty(supplied) || !Hashing.SecretEquals(supplied, configured))
            return Results.Json(new ApiError("unauthorized", "رمز مدیریت اشتباه است."), statusCode: 401);

        return await next(ctx);
    }
}
