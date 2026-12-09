using System.Text.RegularExpressions;

namespace SelfRestaurant.Gateway.Api.Infrastructure.Media;

// Shared by the object-storage adapters (Supabase, S3): same key rules, size limit and
// immutable object names, so both providers accept and reject exactly the same uploads.
public sealed record DishMediaUpload(byte[] Bytes, string ContentType, string ObjectKey)
{
    public const int MaxBytes = 5 * 1024 * 1024;

    public static async Task<DishMediaUpload> ReadAsync(string fileName, Stream content, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(fileName) || fileName.Length > 160
            || !Regex.IsMatch(fileName, "^[a-zA-Z0-9][a-zA-Z0-9_-]*\\.(jpg|jpeg|png|webp)$", RegexOptions.IgnoreCase))
            throw new InvalidOperationException("Invalid media storage key.");
        var mime = Path.GetExtension(fileName).ToLowerInvariant() switch
        {
            ".png" => "image/png", ".webp" => "image/webp", _ => "image/jpeg"
        };
        using var buffer = new MemoryStream();
        var chunk = new byte[81920];
        int count;
        while ((count = await content.ReadAsync(chunk, ct)) != 0)
        {
            if (buffer.Length + count > MaxBytes)
                throw new InvalidOperationException("Media exceeds 5 MiB limit.");
            await buffer.WriteAsync(chunk.AsMemory(0, count), ct);
        }
        if (buffer.Length == 0) throw new InvalidOperationException("Media is empty.");
        // Immutable object names prevent CDN-cached same-key replacements. Keep previous
        // objects until an explicit cleanup AFTER Catalog commits the new URL. Never
        // delete a caller-supplied URL before the separate database operation succeeds.
        var objectKey = "dishes/" + Path.GetFileNameWithoutExtension(fileName) + "-" + Guid.NewGuid().ToString("N")
            + Path.GetExtension(fileName).ToLowerInvariant();
        return new DishMediaUpload(buffer.ToArray(), mime, objectKey);
    }
}
