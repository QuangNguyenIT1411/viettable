using Microsoft.AspNetCore.SignalR;

namespace VietTable.CloudHost.Realtime;

// Server-to-server fan-out between CloudHost instances. A publish reaches every
// subscribed instance (including the publisher); each one then sends to its own
// local SignalR connections. Chosen by Realtime:Provider (SupabasePrivate | Redis).
public interface IPrivateBackplane<THub> where THub : Hub
{
    bool Enabled { get; }
    Task AttachAsync(Func<PrivateGroupEvent, Task> deliver);
    Task DetachAsync();
    Task PublishAsync(PrivateGroupEvent message, CancellationToken ct);
}

public static class PrivateBackplane
{
    public static Type ImplementationFor(IConfiguration configuration) =>
        string.Equals(configuration["Realtime:Provider"], "Redis", StringComparison.Ordinal)
            ? typeof(RedisPrivateBackplane<>) : typeof(SupabasePrivateBackplane<>);
}
