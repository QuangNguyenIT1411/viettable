using System.Text.RegularExpressions;
using SelfRestaurant.Gateway.Api.Infrastructure.Media;

namespace VietTable.CloudHost;

// Staging Catalog retains portable /images paths. Cloud containers do not own
// these files; the same reviewed assets are published to public Storage
// (Supabase bucket, or the S3 bucket behind CloudFront on AWS) under canonical-v1/.
public static class CloudPublicMedia
{
    public static string? Resolve(IConfiguration configuration, string path)
    {
        var provider = configuration["MediaStorage:Provider"];
        var isSupabase = string.Equals(provider, "Supabase", StringComparison.OrdinalIgnoreCase);
        var isS3 = string.Equals(provider, "S3", StringComparison.OrdinalIgnoreCase);
        if ((!isSupabase && !isS3)
            || !Regex.IsMatch(path, "^/images/(?:[a-zA-Z0-9_-]+/)*[a-zA-Z0-9_-]+\\.(?:jpg|jpeg|png|webp|svg)$",
                RegexOptions.IgnoreCase, TimeSpan.FromMilliseconds(100))) return null;
        if (isS3)
            return S3MediaSettings.TryPublicBaseUrl(configuration["MediaStorage:S3:PublicBaseUrl"], out var publicBase)
                ? new Uri(publicBase, "canonical-v1" + path).AbsoluteUri : null;
        if (!Uri.TryCreate(configuration["MediaStorage:Supabase:ProjectUrl"], UriKind.Absolute, out var origin)
            || origin.Scheme != "https" || !origin.IsDefaultPort || origin.AbsolutePath != "/"
            || origin.UserInfo.Length != 0 || origin.Query.Length != 0 || origin.Fragment.Length != 0
            || !origin.Host.EndsWith(".supabase.co", StringComparison.OrdinalIgnoreCase)) return null;
        var bucket = configuration["MediaStorage:Supabase:Bucket"] ?? "";
        if (!Regex.IsMatch(bucket, "^[a-z0-9][a-z0-9-]{0,62}$")) return null;
        return new Uri(origin, "storage/v1/object/public/" + bucket + "/canonical-v1" + path).AbsoluteUri;
    }
}
