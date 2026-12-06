using System.Collections.Concurrent;
using System.Text;
using System.Text.RegularExpressions;

namespace PouBrowser;

/// <summary>
/// The ad blocker's rules: which requests to drop, and what to hide or run inside a page. Reads the
/// Adblock Plus / AdGuard / uBlock Origin filter syntax, a port of Android's <c>FilterEngine.kt</c>.
/// Rules it cannot honour (redirects, header and response rewriting) are left out.
/// ponytail: no binary snapshot as on Android; the lists are parsed at every start on a worker thread.
/// </summary>
sealed class FilterEngine
{
    public const int SCRIPT = 1, IMAGE = 2, CSS = 4, XHR = 8, FRAME = 16, MEDIA = 32, FONT = 64, OTHER = 128,
        DOCUMENT = 256, POPUP = 512, SUBRESOURCES = 255;
    public const int EXEMPT_ALL = 1, EXEMPT_COSMETIC = 2, EXEMPT_GENERIC = 4;

    const int EXCEPTION = 1, IMPORTANT = 2, THIRD = 4, FIRST = 8, MATCH_CASE = 16, HOST_ONLY = 32, REGEX = 64,
        ELEMHIDE = 128, GENERICHIDE = 256;
    const string HIDE = "{display:none!important}";

    public sealed record Scriptlet(string Name, List<string> Args);

    /// <summary>What one page gets: finished CSS rules, rules for the extended-CSS library, scripts and scriptlets.</summary>
    public sealed record PageRules(List<string> Css, List<string> Extended, List<string> Js, List<Scriptlet> Scriptlets)
    {
        public bool IsEmpty => Css.Count == 0 && Extended.Count == 0 && Js.Count == 0 && Scriptlets.Count == 0;
    }

    readonly HashSet<string> plainHosts;
    readonly Index requests, pages;
    readonly string[] genericHide;
    readonly Dictionary<string, string[]> cosmetic;
    readonly Dictionary<string, HashSet<string>> uncosmetic;
    public int Count { get; }

    FilterEngine(HashSet<string> plainHosts, Index requests, Index pages, string[] genericHide,
        Dictionary<string, string[]> cosmetic, Dictionary<string, HashSet<string>> uncosmetic, int count)
    {
        this.plainHosts = plainHosts;
        this.requests = requests;
        this.pages = pages;
        this.genericHide = genericHide;
        this.cosmetic = cosmetic;
        this.uncosmetic = uncosmetic;
        Count = count;
        genericCss = new(() => string.Join("\n", genericHide.Select(s => s + HIDE)));
    }

    public static FilterEngine Parse(IEnumerable<string> lines)
    {
        var builder = new Builder();
        foreach (var line in lines) builder.Add(line);
        return builder.Build();
    }

    /// <summary><paramref name="pageHost"/> is the page the request comes from; null when unknown.</summary>
    public bool Blocks(string url, string host, string? pageHost, int type)
    {
        bool? third = pageHost == null ? null : SiteOf(pageHost) != SiteOf(host);
        bool block = false, blockImportant = false, allow = false, allowImportant = false;
        if ((type & (DOCUMENT | POPUP)) == 0)
            foreach (var suffix in Suffixes(host)) if (plainHosts.Contains(suffix)) block = true;
        foreach (var (rule, viaHost) in requests.Candidates(url.ToLowerInvariant(), host, pageHost))
        {
            var exception = (rule.Flags & EXCEPTION) != 0;
            var important = (rule.Flags & IMPORTANT) != 0;
            var known = exception ? (important ? allowImportant : allow) : (important ? blockImportant : block);
            if (known || !rule.Applies(type, third, pageHost) || !rule.Matches(url, viaHost)) continue;
            if (exception) { if (important) allowImportant = true; else allow = true; }
            else if (important) blockImportant = true;
            else block = true;
        }
        return !allowImportant && (blockImportant || (block && !allow));
    }

    /// <summary>Compiles the rules that every request meets, so the first pages do not pay for it. Call off the UI thread.</summary>
    public void Warm() => requests.Warm();

    /// <summary>Whether a list bans the page itself: <c>$document</c> rules, and <c>$popup</c> rules for a page another page sends the tab to.</summary>
    public bool BlocksPage(string url, string host, string? fromHost) =>
        Blocks(url, host, host, DOCUMENT) || (fromHost != null && Blocks(url, host, fromHost, POPUP));

    /// <summary>Exceptions that switch the blocker off for a whole page: a mask of EXEMPT_ALL, EXEMPT_COSMETIC, EXEMPT_GENERIC.</summary>
    public int Exemptions(string url, string host)
    {
        var mask = 0;
        foreach (var (rule, viaHost) in pages.Candidates(url.ToLowerInvariant(), host, host))
        {
            if (rule.Excludes(host) || !rule.Matches(url, viaHost)) continue;
            if ((rule.Types & DOCUMENT) != 0) mask |= EXEMPT_ALL;
            if ((rule.Flags & ELEMHIDE) != 0) mask |= EXEMPT_COSMETIC;
            if ((rule.Flags & GENERICHIDE) != 0) mask |= EXEMPT_GENERIC;
        }
        return mask;
    }

    readonly Lazy<string> genericCss;

    /// <summary>The hide-everywhere selectors as one style sheet; one rule per selector, so a bad one only loses itself.</summary>
    public string GenericCss => genericCss.Value;

    /// <summary>Null when the full <see cref="GenericCss"/> applies to this host, else the sheet without the selectors excepted there.</summary>
    public string? GenericCssFor(string host)
    {
        var off = Off(Keys(host));
        if (off.Count == 0 || !genericHide.Any(off.Contains)) return null;
        return string.Join("\n", genericHide.Where(s => !off.Contains(s)).Select(s => s + HIDE));
    }

    HashSet<string> Off(List<string> keys)
    {
        var off = new HashSet<string>();
        foreach (var key in keys) if (uncosmetic.TryGetValue(key, out var set)) off.UnionWith(set);
        return off;
    }

    public PageRules Page(string host)
    {
        var keys = Keys(host);
        var off = Off(keys);
        var rules = new PageRules([], [], [], []);
        var seen = new HashSet<string>();
        foreach (var key in keys)
        {
            if (!cosmetic.TryGetValue(key, out var entries)) continue;
            foreach (var entry in entries)
            {
                var body = entry[1..];
                if (off.Contains(body) || !seen.Add(entry)) continue;
                switch (entry[0])
                {
                    case 'h': rules.Css.Add(body + HIDE); break;
                    case 's': rules.Css.Add(body); break;
                    case 'x':
                        rules.Extended.Add(body.EndsWith('}') ? body
                            : body.EndsWith(":remove()", StringComparison.Ordinal) ? body[..^":remove()".Length] + " { remove: true; }"
                            : body + " { display: none !important; }");
                        break;
                    case 'j': rules.Js.Add(body); break;
                    case 'l': if (ParseScriptlet(body) is { } s) rules.Scriptlets.Add(s); break;
                }
            }
        }
        return rules;
    }

    /// <summary>Host and its parent domains, each also with the public suffix as <c>*</c> (<c>google.*</c>), then "" for rules that apply everywhere.</summary>
    static List<string> Keys(string host)
    {
        var keys = new List<string>();
        var suffix = After(SiteOf(host), '.');
        foreach (var it in Suffixes(host))
        {
            keys.Add(it);
            if (suffix.Length > 0 && it.EndsWith("." + suffix, StringComparison.Ordinal)) keys.Add(it[..^suffix.Length] + "*");
        }
        keys.Add("");
        return keys;
    }

    static string After(string text, char c) => text.IndexOf(c) is var i and >= 0 ? text[(i + 1)..] : "";

    internal sealed class Rule(string pattern, int flags, int types, string[]? exclude)
    {
        public readonly string Pattern = pattern;
        public readonly int Flags = flags, Types = types;
        public readonly string[]? Exclude = exclude;
        Regex? compiled;
        volatile bool broken;

        public bool Excludes(string pageHost) => Exclude != null && Suffixes(pageHost).Any(s => Array.IndexOf(Exclude, s) >= 0);

        public bool Applies(int type, bool? third, string? pageHost)
        {
            if (Types == 0) { if ((type & (DOCUMENT | POPUP)) != 0) return false; }
            else if ((Types & type) == 0) return false;
            if ((Flags & THIRD) != 0 && third != true) return false;
            if ((Flags & FIRST) != 0 && third != false) return false;
            if (Exclude != null && (pageHost == null || Excludes(pageHost))) return false;
            return true;
        }

        /// <summary><paramref name="viaHost"/>: found through its host in the index, which for a bare <c>||host^</c> rule is the whole match.</summary>
        public bool Matches(string url, bool viaHost)
        {
            if (viaHost && (Flags & HOST_ONLY) != 0) return true;
            if (broken) return false;
            try
            {
                compiled ??= Compile();
                return compiled.IsMatch(url);
            }
            catch (Exception e) when (e is ArgumentException or RegexMatchTimeoutException)
            {
                broken = true;
                return false;
            }
        }

        // Compiled on first use: only rules whose host or keyword shows up in a request ever get here.
        Regex Compile()
        {
            var options = RegexOptions.CultureInvariant | ((Flags & MATCH_CASE) != 0 ? RegexOptions.None : RegexOptions.IgnoreCase);
            var timeout = TimeSpan.FromMilliseconds(50);   // a list's regex must not hang the UI thread
            // The lists' own regexes are tested against every request (they have no host or keyword to index), so
            // they are compiled to IL: several times faster per match, compiled ahead on a worker by Warm().
            if ((Flags & REGEX) != 0) return new Regex(Pattern[1..^1], options | RegexOptions.Compiled, timeout);
            var regex = new StringBuilder();
            int start = 0, end = Pattern.Length;
            if (Pattern.StartsWith("||", StringComparison.Ordinal)) { regex.Append(@"^[a-z][a-z0-9+.-]*://(?:[^/?#]*\.)?"); start = 2; }
            else if (Pattern.StartsWith('|')) { regex.Append('^'); start = 1; }
            var toEnd = end > start && Pattern[end - 1] == '|';
            if (toEnd) end--;
            for (var i = start; i < end; i++)
            {
                var c = Pattern[i];
                if (c == '*') regex.Append(".*");
                else if (c == '^') regex.Append("(?:[^A-Za-z0-9_.%-]|$)");   // a separator, or the end of the address
                else if (c > 127 || char.IsLetterOrDigit(c) || c == '_') regex.Append(c);
                else regex.Append('\\').Append(c);
            }
            if (toEnd) regex.Append('$');
            return new Regex(regex.ToString(), options, timeout);
        }
    }

    /// <summary>Finds the few rules worth testing for a request: by host, by a keyword of the address, or by the page it is on.</summary>
    internal sealed class Index(Dictionary<string, Rule[]> byHost, Dictionary<string, Rule[]> byToken, Dictionary<string, Rule[]> byPage, Rule[] rest)
    {
        public IEnumerable<(Rule rule, bool viaHost)> Candidates(string lowerUrl, string host, string? pageHost)
        {
            foreach (var suffix in Suffixes(host))
                if (byHost.TryGetValue(suffix, out var list)) foreach (var rule in list) yield return (rule, true);
            foreach (var token in LowerTokens(lowerUrl))
                if (byToken.TryGetValue(token, out var list)) foreach (var rule in list) yield return (rule, false);
            if (pageHost != null)
            {
                var ending = After(SiteOf(pageHost), '.');
                foreach (var suffix in Suffixes(pageHost))
                {
                    if (byPage.TryGetValue(suffix, out var list)) foreach (var rule in list) yield return (rule, false);
                    // Rules written for "name.*": the page's public suffix stands in for the star.
                    if (ending.Length > 0 && suffix.EndsWith("." + ending, StringComparison.Ordinal) && byPage.TryGetValue(suffix[..^ending.Length] + "*", out var any))
                        foreach (var rule in any) yield return (rule, false);
                }
            }
            if (gate is { } g)
            {
                if (g.Regex.IsMatch(lowerUrl)) foreach (var rule in g.Gated) yield return (rule, false);
                foreach (var rule in g.Others) yield return (rule, false);
            }
            else foreach (var rule in rest) yield return (rule, false);
        }

        /// <summary>The lists' own regexes joined into one, which a request passes in a single run; only on a hit are they tried one by one.</summary>
        sealed record Gate(Regex Regex, Rule[] Gated, Rule[] Others);
        volatile Gate? gate;

        public void Warm()
        {
            var gated = new List<Rule>();
            var others = new List<Rule>();
            var parts = new List<string>();
            const RegexOptions options = RegexOptions.NonBacktracking | RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
            // The joined lists need about 120 000 automaton nodes; .NET stops at 10 000 unless told otherwise.
            AppContext.SetData("REGEX_NONBACKTRACKING_MAX_AUTOMATA_SIZE", 1_000_000);
            foreach (var rule in rest)
            {
                rule.Matches("", false);
                // The joined regex only has to let every match through: lookarounds and backreferences, which it
                // cannot run, are widened away, and it ignores case even for case-sensitive rules.
                if ((rule.Flags & REGEX) != 0)
                {
                    try
                    {
                        var wide = Widened(rule.Pattern[1..^1]);
                        _ = new Regex(wide, options);
                        parts.Add("(?:" + wide + ")");
                        gated.Add(rule);
                        continue;
                    }
                    catch (Exception e) when (e is ArgumentException or NotSupportedException) { }
                }
                others.Add(rule);
            }
            if (gated.Count < 2) return;
            try { gate = new Gate(new Regex(string.Join("|", parts), options, TimeSpan.FromMilliseconds(50)), gated.ToArray(), others.ToArray()); }
            catch (Exception e) when (e is ArgumentException or NotSupportedException) { }
        }

        /// <summary>A regex that matches at least what <paramref name="pattern"/> matches, without lookarounds or backreferences.</summary>
        static string Widened(string pattern)
        {
            var o = new StringBuilder(pattern.Length);
            for (var i = 0; i < pattern.Length; i++)
            {
                var c = pattern[i];
                if (c == '\\' && i + 1 < pattern.Length)
                {
                    var next = pattern[++i];
                    if (next is >= '1' and <= '9') o.Append(".*");   // backreference: any text
                    else o.Append(c).Append(next);
                    continue;
                }
                if (c == '[')
                {
                    var end = ClassEnd(pattern, i);
                    o.Append(pattern, i, end - i + 1);
                    i = end;
                    continue;
                }
                var rest = pattern.AsSpan(i);
                if (rest.StartsWith("(?=") || rest.StartsWith("(?!") || rest.StartsWith("(?<=") || rest.StartsWith("(?<!"))
                {
                    // A lookaround only narrows a match: leaving it out lets more through.
                    var depth = 0;
                    for (; i < pattern.Length; i++)
                    {
                        if (pattern[i] == '\\') { i++; continue; }
                        if (pattern[i] == '[') { i = ClassEnd(pattern, i); continue; }
                        if (pattern[i] == '(') depth++;
                        else if (pattern[i] == ')' && --depth == 0) break;
                    }
                    continue;
                }
                o.Append(c);
            }
            return o.ToString();
        }

        static int ClassEnd(string pattern, int open)
        {
            for (var i = open + 1; i < pattern.Length; i++)
            {
                if (pattern[i] == '\\') i++;
                else if (pattern[i] == ']' && i > open + 1) return i;
            }
            throw new ArgumentException("Unclosed character class");
        }
    }

    sealed class Builder
    {
        readonly HashSet<string> plain = [];
        readonly List<Rule> rules = [];
        readonly List<List<string>?> includes = [];
        readonly List<string> raws = [];
        readonly HashSet<string> bad = [];
        readonly List<string> generic = [];
        readonly HashSet<string> genericSeen = [];
        readonly Dictionary<string, List<string>> cosmetic = [];
        readonly Dictionary<string, HashSet<string>> uncosmetic = [];
        readonly Dictionary<string, string> shared = [];

        public void Add(string line)
        {
            var text = line.Trim();
            if (text.Length == 0 || text[0] == '!' || text[0] == '[' || text.StartsWith("# ", StringComparison.Ordinal) || text == "#") return;
            // Most lines are network rules: only one with a '#' can be a cosmetic rule, so skip the regex otherwise.
            if (!text.StartsWith('|') && !text.StartsWith("@@", StringComparison.Ordinal) && text.Contains('#'))
            {
                var match = cosmeticShape.Match(text);
                if (match.Success && domainsShape.IsMatch(match.Groups[1].Value))
                {
                    AddCosmetic(match.Groups[1].Value, match.Groups[2].Value, match.Groups[3].Value);
                    return;
                }
            }
            AddNetwork(text);
        }

        void AddNetwork(string text)
        {
            var body = text;
            var flags = 0;
            if (body.StartsWith("@@", StringComparison.Ordinal)) { flags = EXCEPTION; body = body[2..]; }
            var exception = flags != 0;
            int types = 0, negated = 0;
            List<string>? include = null, exclude = null;
            bool unsupported = false, unreadable = false;
            var cut = body.LastIndexOf('$');
            if (cut >= 0 && cut < body.Length - 1 && optionsShape.IsMatch(body[(cut + 1)..]))
            {
                var badfilter = false;
                var kept = new List<string>();
                foreach (var option in body[(cut + 1)..].Split(','))
                {
                    var name = option.Split('=')[0].ToLowerInvariant();
                    if (name == "badfilter") { badfilter = true; continue; }
                    kept.Add(option);
                    if (typeNames.TryGetValue(name.TrimStart('~'), out var type))
                    {
                        if (name.StartsWith('~')) negated |= type; else types |= type;
                    }
                    else if (name == "all") types = SUBRESOURCES | DOCUMENT | POPUP;
                    else if (name is "third-party" or "3p") flags |= THIRD;
                    else if (name is "~third-party" or "1p" or "first-party") flags |= FIRST;
                    else if (name == "important") flags |= IMPORTANT;
                    else if (name == "match-case") flags |= MATCH_CASE;
                    else if (name == "_") { }
                    else if (exception && name is "elemhide" or "ehide") flags |= ELEMHIDE;
                    else if (exception && name is "generichide" or "ghide") flags |= GENERICHIDE;
                    else if (name is "domain" or "from")
                    {
                        foreach (var entry in After(option, '=').ToLowerInvariant().Split('|'))
                        {
                            var negative = entry.StartsWith('~');
                            var domain = negative ? entry[1..] : entry;
                            if (domain.Length == 0) continue;
                            // "name.*" (any ending) is understood in "only on" lists. A domain the engine cannot
                            // read makes the rule unusable: left out of an "except on" list it would over-block,
                            // and an "only on" list emptied of all its domains would apply everywhere.
                            var anyEnding = !negative && domain.EndsWith(".*", StringComparison.Ordinal) && !domain[..^1].Contains('*');
                            if ((domain.Contains('*') && !anyEnding) || domain.Contains('/'))
                            {
                                if (negative) unsupported = true; else unreadable = true;
                                continue;
                            }
                            if (negative) (exclude ??= []).Add(domain); else (include ??= []).Add(domain);
                        }
                        if (include == null && (unreadable || exclude == null)) unsupported = true;
                    }
                    else unsupported = true;
                }
                body = body[..cut];
                if (badfilter)
                {
                    bad.Add((exception ? "@@" : "") + body + (kept.Count == 0 ? "" : "$" + string.Join(',', kept)));
                    return;
                }
            }
            if (unsupported) return;
            if (types == 0 && negated != 0) types = SUBRESOURCES & ~negated;
            if (flags == 0 && types == 0 && include == null && exclude == null)
            {
                var host = plainShape.Match(body) is { Success: true } m ? m.Groups[1].Value.ToLowerInvariant() : null;
                if (host != null && ValidHost(host)) { plain.Add(host); return; }
            }
            if (body.Length > 1 && body.StartsWith('/') && body.EndsWith('/')) flags |= REGEX;
            rules.Add(new Rule(body, flags, types, exclude?.ToArray()));
            includes.Add(include);
            raws.Add(text);
        }

        void AddCosmetic(string domains, string marker, string rawBody)
        {
            var body = rawBody.Trim();
            var exception = marker.StartsWith("#@", StringComparison.Ordinal);
            var kind = marker.Replace("@", "") switch { "##" => 'h', "#?#" or "#$?#" => 'x', "#$#" => 's', _ => 'j' };
            if (kind == 'h')
            {
                if (body.StartsWith("+js(", StringComparison.Ordinal) && body.EndsWith(')')) kind = 'l';
                else if (body.StartsWith('^')) return;   // rewrites the page's HTML before it is parsed: not possible here
                else if (body.Contains(":style(") && styleCall.Match(body) is { Success: true } style)
                {
                    body = body[..style.Index] + " { " + style.Groups[1].Value + " }";
                    kind = 's';
                }
            }
            else if (kind == 'j' && body.StartsWith("//scriptlet(", StringComparison.Ordinal)) kind = 'l';
            if ((kind == 'h' || kind == 's') && body.Contains(":") && extendedPseudo.IsMatch(body)) kind = 'x';
            // Style rules come from the lists into every matching page: none may fetch anything or break out of its block.
            if (kind is 's' or 'x')
            {
                var lower = body.ToLowerInvariant();
                if (lower.Contains("url(") || lower.Contains("@import") || lower.Contains("image-set(") || lower.Contains("expression(") || lower.Contains('\\')) return;
            }
            if (kind == 'h' && (body.Contains('{') || body.Contains('}'))) return;
            if (kind == 's' && !body.EndsWith('}')) return;
            if (!shared.TryAdd(body, body)) body = shared[body];

            var on = new List<string>();
            var off = new List<string>();
            foreach (var entry in domains.ToLowerInvariant().Split(','))
            {
                if (entry.Length == 0) continue;
                if (entry.StartsWith('~')) off.Add(entry[1..]); else on.Add(entry);
            }
            if (exception)
            {
                if (on.Count == 0) on.Add("");
                foreach (var domain in on) Set(uncosmetic, domain).Add(body);
                return;
            }
            foreach (var domain in off) Set(uncosmetic, domain).Add(body);
            if (on.Count == 0)
            {
                if (kind == 'h')
                {
                    if (genericSeen.Add(body)) generic.Add(body);
                    return;
                }
                on.Add("");
            }
            var item = kind + body;
            foreach (var domain in on)
            {
                if (!cosmetic.TryGetValue(domain, out var list)) cosmetic[domain] = list = [];
                list.Add(item);
            }
        }

        static HashSet<string> Set(Dictionary<string, HashSet<string>> map, string key)
        {
            if (!map.TryGetValue(key, out var set)) map[key] = set = [];
            return set;
        }

        public FilterEngine Build()
        {
            foreach (var key in bad) if (plainShape.Match(key) is { Success: true } m) plain.Remove(m.Groups[1].Value.ToLowerInvariant());
            var requests = new IndexBuilder();
            var pageRules = new IndexBuilder();
            var count = plain.Count;
            for (var i = 0; i < rules.Count; i++)
            {
                if (bad.Contains(raws[i])) continue;
                var rule = rules[i];
                var pageRule = (rule.Flags & EXCEPTION) != 0 &&
                    ((rule.Flags & (ELEMHIDE | GENERICHIDE)) != 0 || (rule.Types & DOCUMENT) != 0);
                (pageRule ? pageRules : requests).Add(rule, includes[i]);
                count++;
            }
            if (uncosmetic.TryGetValue("", out var everywhere)) generic.RemoveAll(everywhere.Contains);
            count += generic.Count + cosmetic.Values.Sum(l => l.Count);
            return new FilterEngine(plain, requests.Build(), pageRules.Build(), generic.ToArray(),
                cosmetic.ToDictionary(p => p.Key, p => p.Value.ToArray()), uncosmetic, count);
        }
    }

    sealed class IndexBuilder
    {
        readonly Dictionary<string, List<Rule>> byHost = [], byToken = [], byPage = [];
        readonly List<Rule> rest = [];

        static void Put(Dictionary<string, List<Rule>> map, string key, Rule rule)
        {
            if (!map.TryGetValue(key, out var list)) map[key] = list = [];
            list.Add(rule);
        }

        public void Add(Rule rule, List<string>? include)
        {
            if (include != null)
            {
                foreach (var domain in include) Put(byPage, domain, rule);
                return;
            }
            if ((rule.Flags & REGEX) != 0) { rest.Add(rule); return; }
            var pattern = rule.Pattern.ToLowerInvariant();
            if (pattern.StartsWith("||", StringComparison.Ordinal))
            {
                var end = 2;
                while (end < pattern.Length && (char.IsLetterOrDigit(pattern[end]) || pattern[end] == '.' || pattern[end] == '-')) end++;
                var host = pattern[2..end];
                var tail = pattern[end..];
                if (ValidHost(host) && (tail.Length == 0 || "^/:?|".Contains(tail[0])))
                {
                    var bare = tail.Length == 0 || tail == "^";
                    Put(byHost, host, bare ? new Rule(rule.Pattern, rule.Flags | HOST_ONLY, rule.Types, rule.Exclude) : rule);
                    return;
                }
            }
            if (Keyword(pattern) is { } token) Put(byToken, token, rule); else rest.Add(rule);
        }

        public Index Build() => new(Arrays(byHost), Arrays(byToken), Arrays(byPage), rest.ToArray());

        static Dictionary<string, Rule[]> Arrays(Dictionary<string, List<Rule>> map) => map.ToDictionary(p => p.Key, p => p.Value.ToArray());
    }

    static readonly Dictionary<string, int> typeNames = new()
    {
        ["script"] = SCRIPT, ["image"] = IMAGE, ["stylesheet"] = CSS, ["css"] = CSS,
        ["xmlhttprequest"] = XHR, ["xhr"] = XHR, ["subdocument"] = FRAME, ["frame"] = FRAME,
        ["media"] = MEDIA, ["font"] = FONT, ["other"] = OTHER, ["websocket"] = OTHER, ["ping"] = OTHER,
        ["beacon"] = OTHER, ["object"] = OTHER, ["object-subrequest"] = OTHER,
        ["document"] = DOCUMENT, ["doc"] = DOCUMENT, ["popup"] = POPUP,
    };
    static readonly Regex cosmeticShape = new(@"^([^#\s]*)(#@?(?:[$][?]|[$]|[?]|%)?#)(.+)$", RegexOptions.Compiled);
    static readonly Regex domainsShape = new(@"^[a-zA-Z0-9.,~*_-]*$", RegexOptions.Compiled);
    static readonly Regex optionsShape = new(@"^~?[a-zA-Z0-9_-]+(=[^,]*)?(,~?[a-zA-Z0-9_-]+(=[^,]*)?)*$", RegexOptions.Compiled);
    static readonly Regex plainShape = new(@"^\|\|([a-zA-Z0-9.-]+)\^$", RegexOptions.Compiled);
    static readonly Regex styleCall = new(@":style\((.*)\)$", RegexOptions.Compiled);
    static readonly Regex extendedPseudo = new(
        @":(?:has-text|contains|matches-css|matches-css-before|matches-css-after|matches-attr|matches-property|" +
        @"matches-path|matches-media|upward|nth-ancestor|xpath|min-text-length|if|if-not|remove|watch-attr|others|-abp-[a-z-]+)\(",
        RegexOptions.Compiled);
    static readonly HashSet<string> commonTokens = ["http", "https", "www", "com", "net", "org", "html", "php", "js", "css", "cdn"];

    static readonly ConcurrentDictionary<string, string> sites = new();

    /// <summary>Registrable domain of a host ("bbc.co.uk"), cached: asked for on every request.</summary>
    public static string SiteOf(string host)
    {
        if (sites.TryGetValue(host, out var known)) return known;
        if (sites.Count >= 4096) sites.Clear();   // ponytail: drops the whole cache instead of the oldest entries
        return sites[host] = PublicSuffix.Registrable(host) ?? host;
    }

    static bool ValidHost(string host) =>
        host.Length is > 0 and <= 253 && !host.StartsWith('.') && !host.EndsWith('.') && !host.Contains("..");

    static IEnumerable<string> Suffixes(string host)
    {
        var suffix = host;
        while (true)
        {
            yield return suffix;
            var dot = suffix.IndexOf('.');
            if (dot < 0) yield break;
            suffix = suffix[(dot + 1)..];
        }
    }

    static bool IsToken(char c) => c is >= 'a' and <= 'z' or >= '0' and <= '9';

    static IEnumerable<string> LowerTokens(string lowerUrl)
    {
        var start = -1;
        for (var i = 0; i <= lowerUrl.Length; i++)
        {
            if (i < lowerUrl.Length && IsToken(lowerUrl[i])) { if (start < 0) start = i; continue; }
            if (start >= 0 && i - start >= 2)
            {
                var token = lowerUrl[start..i];
                if (!commonTokens.Contains(token)) yield return token;
            }
            start = -1;
        }
    }

    /// <summary>
    /// The longest run of letters and digits in a pattern that must show up in a matching address as a
    /// whole word: fenced in by separators on both sides, not by a wildcard or an open end.
    /// </summary>
    static string? Keyword(string pattern)
    {
        string? best = null;
        var start = -1;
        for (var i = 0; i <= pattern.Length; i++)
        {
            if (i < pattern.Length && IsToken(pattern[i])) { if (start < 0) start = i; continue; }
            if (start >= 0)
            {
                var fencedLeft = start > 0 && pattern[start - 1] != '*';
                var fencedRight = i < pattern.Length && pattern[i] != '*';
                var word = pattern[start..i];
                if (fencedLeft && fencedRight && word.Length >= 2 && !commonTokens.Contains(word) && word.Length > (best?.Length ?? 0)) best = word;
                start = -1;
            }
        }
        return best;
    }

    /// <summary><c>//scriptlet('name', 'arg')</c> (AdGuard) or <c>+js(name, arg)</c> (uBlock Origin, whose names get the <c>ubo-</c> prefix).</summary>
    internal static Scriptlet? ParseScriptlet(string body)
    {
        var parts = new List<string>();
        if (body.StartsWith("+js(", StringComparison.Ordinal))
        {
            var inner = body[4..^1];
            var part = new StringBuilder();
            for (var i = 0; i <= inner.Length; i++)
            {
                var c = i < inner.Length ? inner[i] : ',';
                if (c == '\\' && i + 1 < inner.Length && inner[i + 1] == ',') { part.Append(','); i++; continue; }
                if (c != ',') { part.Append(c); continue; }
                var value = part.ToString().Trim();
                if (value.Length >= 2 && value[0] == value[^1] && "'\"`".Contains(value[0])) value = value[1..^1];
                parts.Add(value);
                part.Clear();
            }
            return parts.Count == 0 || parts[0].Length == 0 ? null : new Scriptlet("ubo-" + parts[0], parts.Skip(1).ToList());
        }
        var text = body.StartsWith("//scriptlet(", StringComparison.Ordinal) ? body["//scriptlet(".Length..] : body;
        if (text.EndsWith(')')) text = text[..^1];
        for (var i = 0; i < text.Length; i++)
        {
            var quote = text[i];
            if (quote != '\'' && quote != '"') continue;
            var part = new StringBuilder();
            for (i++; i < text.Length && text[i] != quote; i++)
            {
                if (text[i] == '\\' && i + 1 < text.Length && text[i + 1] == quote) i++;
                part.Append(text[i]);
            }
            parts.Add(part.ToString());
        }
        return parts.Count == 0 || parts[0].Length == 0 ? null : new Scriptlet(parts[0], parts.Skip(1).ToList());
    }
}
