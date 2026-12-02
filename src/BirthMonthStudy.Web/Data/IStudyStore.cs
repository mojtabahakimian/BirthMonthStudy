using BirthMonthStudy.Web.Models;

namespace BirthMonthStudy.Web.Data;

public interface IStudyStore
{
    Task<IReadOnlyList<QuestionRecord>> GetActiveQuestionsAsync(CancellationToken ct);

    /// <summary>
    /// Starts a session. With a token hash: the token must exist and be unused; an unfinished
    /// session for the same token is resumed with its original question order.
    /// </summary>
    Task<StartOutcome> StartAsync(string? tokenHash, Func<QuestionOrder> newOrder, string? ipHash, string? userAgent, CancellationToken ct);

    Task<SessionInfo?> GetSessionAsync(Guid sessionId, CancellationToken ct);

    /// <summary>Stores all answers and marks the session completed, atomically.</summary>
    Task<CompleteOutcome> CompleteAsync(SessionInfo session, CompletionData data, CancellationToken ct);

    /// <summary>Adds invite-token hashes. Returns how many were new.</summary>
    Task<int> AddTokenHashesAsync(IReadOnlyCollection<string> hashes, CancellationToken ct);

    Task<StudyStats> GetStatsAsync(CancellationToken ct);

    Task<IReadOnlyList<CompletedRow>> GetCompletedAsync(CancellationToken ct);

    Task LogAsync(string action, string? detail, string? ipHash, CancellationToken ct);
}
