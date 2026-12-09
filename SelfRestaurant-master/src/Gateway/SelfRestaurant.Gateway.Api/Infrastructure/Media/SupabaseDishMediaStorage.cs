using System.Net.Http.Headers;
using System.Text.RegularExpressions;

namespace SelfRestaurant.Gateway.Api.Infrastructure.Media;

public sealed record SupabaseMediaSettings(Uri ProjectUrl, string Bucket, string ServiceKey)
{
    public static SupabaseMediaSettings FromConfiguration(IConfiguration configuration)
    {
        if (!Uri.TryCreate(configuration["MediaStorage:Supabase:ProjectUrl"], UriKind.Absolute, out var url)
            || url.Scheme != "https" || !url.IsDefaultPort || !string.IsNullOrEmpty(url.UserInfo)
            || !string.IsNullOrEmpty(url.Query) || !string.IsNullOrEmpty(url.Fragment)
            || url.AbsolutePath != "/" || !url.Host.EndsWith(".supabase.co", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Invalid Supabase media project URL.");
        var bucket = configuration["MediaStorage:Supabase:Bucket"] ?? "";
        if (!Regex.IsMatch(bucket, "^[a-z0-9][a-z0-9-]{0,62}$"))
            throw new InvalidOperationException("Invalid Supabase media bucket.");
        var key = configuration["MediaStorage:Supabase:ServiceKey"] ?? "";
        if (string.IsNullOrWhiteSpace(key) || key.Contains('\r') || key.Contains('\n') || key.StartsWith("sb_publishable_"))
            throw new InvalidOperationException("Backend Supabase service key is required.");
        return new SupabaseMediaSettings(url, bucket, key);
    }

    // Prevent record.ToString() from accidentally including credential material.
    public override string ToString() => "SupabaseMediaSettings (credentials redacted)";
}

public sealed class SupabaseDishMediaStorage(HttpClient http, SupabaseMediaSettings settings) : IDishMediaStorage
{
    public async Task<string> SaveAsync(string fileName, Stream content, string? previousPublicPath, CancellationToken ct)
    {
        var upload = await DishMediaUpload.ReadAsync(fileName, content, ct);
        var objectKey = upload.ObjectKey;
        var path = "storage/v1/object/" + settings.Bucket + "/" + objectKey;
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(settings.ProjectUrl, path));
        request.Headers.Add("apikey", settings.ServiceKey);
        if (!settings.ServiceKey.StartsWith("sb_secret_", StringComparison.Ordinal))
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", settings.ServiceKey);
        request.Content = new ByteArrayContent(upload.Bytes);
        request.Content.Headers.ContentType = new MediaTypeHeaderValue(upload.ContentType);
        request.Headers.CacheControl = new CacheControlHeaderValue { MaxAge = TimeSpan.FromDays(365) };
        HttpResponseMessage response;
        try { response = await http.SendAsync(request, ct); }
        catch (HttpRequestException) { throw new InvalidOperationException("Cloud media upload unavailable."); }
        using (response)
        {
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException($"Cloud media upload rejected (HTTP {(int)response.StatusCode}).");
        }
        return new Uri(settings.ProjectUrl, "storage/v1/object/public/" + settings.Bucket + "/" + objectKey).AbsoluteUri;
    }
}
