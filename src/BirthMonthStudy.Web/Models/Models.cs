namespace BirthMonthStudy.Web.Models;

/// <summary>A question as stored in the database. The month mapping is never stored or sent.</summary>
public sealed record QuestionRecord(string Code, char Section, int SortOrder, string Text, int? ExpectedValue);

/// <summary>What the browser receives: code and text only.</summary>
public sealed record QuestionDto(string Code, string Text);

/// <summary>Display order generated on the server and stored with the participant.</summary>
public sealed record QuestionOrder(IReadOnlyList<string> S, IReadOnlyList<string> O);

public enum StartStatus { Created, Resumed, InvalidToken, TokenAlreadyUsed }

public sealed record StartOutcome(StartStatus Status, Guid SessionId, QuestionOrder? Order);

public sealed record SessionInfo(int ParticipantId, Guid SessionId, string Status, QuestionOrder Order, string? TokenHash);

public sealed record AnswerItem(string Code, int Value, int Position);

public sealed record OpenAnswerItem(string Code, string Text, int Position);

public sealed record CompletionData(
    IReadOnlyList<AnswerItem> Answers,
    IReadOnlyList<OpenAnswerItem> OpenAnswers,
    string EncryptedProfile,
    int? ClientDurationSec);

public enum CompleteStatus { Completed, AlreadyCompleted, TokenAlreadyUsed }

public sealed record CompleteOutcome(CompleteStatus Status, string? PublicCode);

public sealed record StudyStats(int InProgress, int Completed, int TokensIssued, int TokensUsed);

public sealed record CompletedRow(
    string PublicCode,
    DateTime StartedAtUtc,
    DateTime SubmittedAtUtc,
    int? ClientDurationSec,
    string? TokenHash,
    string? IpHash,
    IReadOnlyDictionary<string, int> Answers,
    IReadOnlyDictionary<string, string> OpenAnswers,
    string OrderJson,
    string EncryptedProfile);

// ---------- API payloads ----------

public sealed record StartRequest(string? Token);

public sealed record StartResponse(Guid SessionId, bool Resumed, IReadOnlyList<QuestionDto> Statements, IReadOnlyList<QuestionDto> OpenQuestions);

public sealed record SubmitRequest(
    Guid SessionId,
    Dictionary<string, int>? Answers,
    Dictionary<string, string>? OpenAnswers,
    string? EncryptedProfile,
    int? ClientDurationSec);

public sealed record TokenUploadRequest(List<string>? Hashes);

public sealed record ApiError(string Error, string Message);
