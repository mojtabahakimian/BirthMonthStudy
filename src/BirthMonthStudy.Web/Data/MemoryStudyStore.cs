using System.Text.Json;
using BirthMonthStudy.Web.Models;

namespace BirthMonthStudy.Web.Data;

/// <summary>
/// In-memory storage for trying the app without SQL Server ("Storage": "Memory").
/// Everything is lost when the app stops. Never use it for the real study.
/// </summary>
public sealed class MemoryStudyStore : IStudyStore
{
    private readonly object _gate = new();
    private readonly IReadOnlyList<QuestionRecord> _questions;
    private readonly Dictionary<string, DateTime?> _tokens = new(StringComparer.Ordinal);
    private readonly List<Participant> _participants = new();
    private int _codeSeq;

    private sealed class Participant
    {
        public int Id;
        public Guid SessionId;
        public string? TokenHash;
        public string Status = "Started";
        public QuestionOrder Order = new(Array.Empty<string>(), Array.Empty<string>());
        public DateTime StartedAtUtc;
        public DateTime? SubmittedAtUtc;
        public int? Duration;
        public string? IpHash;
        public string? Code;
        public string Encrypted = "";
        public Dictionary<string, int> Answers = new();
        public Dictionary<string, string> Opens = new();
    }

    public MemoryStudyStore(string questionsJsonPath)
    {
        var json = File.ReadAllText(questionsJsonPath);
        var items = JsonSerializer.Deserialize<List<SeedQuestion>>(json, new JsonSerializerOptions { PropertyNameCaseInsensitive = true })
                    ?? new List<SeedQuestion>();
        _questions = items.Select(q => new QuestionRecord(q.Code, q.Section[0], q.SortOrder, q.Text, q.ExpectedValue))
                          .OrderBy(q => q.SortOrder).ToList();
    }

    private sealed class SeedQuestion
    {
        public string Code { get; set; } = "";
        public string Section { get; set; } = "B";
        public int SortOrder { get; set; }
        public string Text { get; set; } = "";
        public int? ExpectedValue { get; set; }
    }

    public Task<IReadOnlyList<QuestionRecord>> GetActiveQuestionsAsync(CancellationToken ct) => Task.FromResult(_questions);

    public Task<StartOutcome> StartAsync(string? tokenHash, Func<QuestionOrder> newOrder, string? ipHash, string? userAgent, CancellationToken ct)
    {
        lock (_gate)
        {
            if (tokenHash is not null)
            {
                if (!_tokens.TryGetValue(tokenHash, out var used)) return Task.FromResult(new StartOutcome(StartStatus.InvalidToken, Guid.Empty, null));
                if (used is not null) return Task.FromResult(new StartOutcome(StartStatus.TokenAlreadyUsed, Guid.Empty, null));
                var existing = _participants.LastOrDefault(p => p.TokenHash == tokenHash && p.Status == "Started");
                if (existing is not null) return Task.FromResult(new StartOutcome(StartStatus.Resumed, existing.SessionId, existing.Order));
            }
            var p = new Participant
            {
                Id = _participants.Count + 1,
                SessionId = Guid.NewGuid(),
                TokenHash = tokenHash,
                Order = newOrder(),
                StartedAtUtc = DateTime.UtcNow,
                IpHash = ipHash,
            };
            _participants.Add(p);
            return Task.FromResult(new StartOutcome(StartStatus.Created, p.SessionId, p.Order));
        }
    }

    public Task<SessionInfo?> GetSessionAsync(Guid sessionId, CancellationToken ct)
    {
        lock (_gate)
        {
            var p = _participants.FirstOrDefault(x => x.SessionId == sessionId);
            return Task.FromResult(p is null ? null : new SessionInfo(p.Id, p.SessionId, p.Status, p.Order, p.TokenHash));
        }
    }

    public Task<CompleteOutcome> CompleteAsync(SessionInfo session, CompletionData data, CancellationToken ct)
    {
        lock (_gate)
        {
            var p = _participants.First(x => x.Id == session.ParticipantId);
            if (p.Status != "Started") return Task.FromResult(new CompleteOutcome(CompleteStatus.AlreadyCompleted, null));
            if (p.TokenHash is not null)
            {
                if (_tokens[p.TokenHash] is not null) return Task.FromResult(new CompleteOutcome(CompleteStatus.TokenAlreadyUsed, null));
                _tokens[p.TokenHash] = DateTime.UtcNow;
            }
            p.Status = "Completed";
            p.SubmittedAtUtc = DateTime.UtcNow;
            p.Duration = data.ClientDurationSec;
            p.Encrypted = data.EncryptedProfile;
            p.Answers = data.Answers.ToDictionary(a => a.Code, a => a.Value);
            p.Opens = data.OpenAnswers.ToDictionary(o => o.Code, o => o.Text);
            var n = ++_codeSeq;
            p.Code = n < 100 ? $"P{n:00}" : $"P{n}";
            return Task.FromResult(new CompleteOutcome(CompleteStatus.Completed, p.Code));
        }
    }

    public Task<int> AddTokenHashesAsync(IReadOnlyCollection<string> hashes, CancellationToken ct)
    {
        lock (_gate)
        {
            var added = 0;
            foreach (var h in hashes)
                if (_tokens.TryAdd(h, null)) added++;
            return Task.FromResult(added);
        }
    }

    public Task<StudyStats> GetStatsAsync(CancellationToken ct)
    {
        lock (_gate)
        {
            return Task.FromResult(new StudyStats(
                _participants.Count(p => p.Status == "Started"),
                _participants.Count(p => p.Status == "Completed"),
                _tokens.Count,
                _tokens.Values.Count(v => v is not null)));
        }
    }

    public Task<IReadOnlyList<CompletedRow>> GetCompletedAsync(CancellationToken ct)
    {
        lock (_gate)
        {
            IReadOnlyList<CompletedRow> rows = _participants
                .Where(p => p.Status == "Completed")
                .Select(p => new CompletedRow(p.Code!, p.StartedAtUtc, p.SubmittedAtUtc!.Value, p.Duration, p.TokenHash, p.IpHash,
                                              p.Answers, p.Opens, OrderJson.Serialize(p.Order), p.Encrypted))
                .ToList();
            return Task.FromResult(rows);
        }
    }

    public Task LogAsync(string action, string? detail, string? ipHash, CancellationToken ct) => Task.CompletedTask;
}
