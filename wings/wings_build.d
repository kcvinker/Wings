// wings_build.d - Wings builder, a tool to projects using Wings GUI library in D Lang.
// Lives in: wings/wings_build.d
// Built exe lives in: project folder / wings_build.exe
// Res lives in: wings/wings.res
// Usage:
//   wings app.d -run               -> debug build + run, out = app.exe, console visible
//   wings app.d -build             -> release build, out = app.exe, /subsystem:windows
//   wings app.d -build -of=MyApp.exe -> release build, out = MyApp.exe
// Autodetect: wings/ next to app.d => copy mode, else shared mode (lib via exe path)
module wings.wings_build;

import std.algorithm;
import std.array;
import std.conv;
import std.digest.sha;
import std.file;
import std.path;
import std.process;
import std.regex;
import std.stdio;
import std.string;

immutable string[] RESOURCE_FUNCS = [
    "setTrayIcon",
    "setImage",
    "loadIcon",
    "loadImage",
    "PictureBox",
    "TrayIcon",
    "showBalloon",
    "setTempIcon"
];

immutable string[] RESOURCE_PROPS = [
    "iconPath",
    "imagePath",
    "picturePath",
    "backgroundImage",
];

immutable string EXE_ICON_FUNC = "setExeIcon";

immutable string MANIFEST_TEMPLATE = q"MANIFEST
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <assemblyIdentity
    version="1.0.0.0"
    processorArchitecture="*"
    name="{app_name}.App"
    type="win32" />
  <description>{app_name}</description>
  <dependency>
    <dependentAssembly>
      <assemblyIdentity
        type="win32"
        name="Microsoft.Windows.Common-Controls"
        version="6.0.0.0"
        processorArchitecture="*"
        publicKeyToken="6595b64144ccf1df"
        language="*" />
    </dependentAssembly>
  </dependency>
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true</dpiAware>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
    </windowsSettings>
  </application>
</assembly>
MANIFEST";

struct Resource
{
    string name;
    string path;
    bool isExeIcon;
    int id;
    string kind;
}

string normKey(string p)
{
    return p.replace("\\", "/").toLower();
}

string kindFor(string path)
{
    string ext = extension(path).toLower();
    if (ext == ".ico")
        return "ICON";
    if (ext == ".cur")
        return "CURSOR";
    return "RCDATA";
}

Resource[] collectResources(string[] files)
{
    string exeIconPath = null;
    bool hasExeIcon = false;
    string[] normalPaths;
    bool[string] seen;

    void addPath(string p)
    {
        string key = normKey(p);
        if (key !in seen)
        {
            seen[key] = true;
            normalPaths ~= p;
        }
    }

    auto exeCallRe = regex(EXE_ICON_FUNC ~ `\s*\(([^)]*)\)`, "s");
    string funcAlt = RESOURCE_FUNCS.map!(a => escapeRegex(a)).join("|");
    auto funcCallRe = regex(`(?:` ~ funcAlt ~ `)\s*\(([^)]*)\)`, "s");
    auto pathInCallRe = regex(`"([^"]+\.(?:ico|png|jpg|bmp|cur))"`);
    string propAlt = RESOURCE_PROPS.map!(a => escapeRegex(a)).join("|");
    auto propRe = regex(`(?:` ~ propAlt ~ `)\s*=\s*"([^"]+\.(?:ico|png|jpg|bmp|cur))"`);

    foreach (f; files)
    {
        string text;
        try
            text = readText(f);
        catch (Exception)
            continue;

        // 1. Exe icon setter
        foreach (m; matchAll(text, exeCallRe))
        {
            foreach (pm; matchAll(m[1], pathInCallRe))
            {
                string p = pm[1];
                if (p.toLower().endsWith(".ico"))
                {
                    if (hasExeIcon && normKey(exeIconPath) != normKey(p))
                        writefln("WARNING: setExeIcon called twice, using last: %s", p);
                    exeIconPath = p;
                    hasExeIcon = true;
                }
            }
        }

        // 2. Functions / constructors - path can be any arg
        foreach (m; matchAll(text, funcCallRe))
        {
            foreach (pm; matchAll(m[1], pathInCallRe))
                addPath(pm[1]);
        }

        // 3. Properties
        foreach (m; matchAll(text, propRe))
            addPath(m[1]);
    }

    Resource[] resources;
    if (hasExeIcon)
    {
        Resource r;
        r.name = "AppIcon";
        r.path = exeIconPath;
        r.isExeIcon = true;
        r.id = 1;
        r.kind = kindFor(exeIconPath);
        resources ~= r;
    }

    int nextId = 101;
    foreach (p; normalPaths)
    {
        if (hasExeIcon && normKey(p) == normKey(exeIconPath))
            continue;
        Resource r;
        r.name = baseName(p).stripExtension();
        r.path = p;
        r.isExeIcon = false;
        r.id = nextId++;
        r.kind = kindFor(p);
        resources ~= r;
    }
    return resources;
}

string escapeRegex(string s)
{
    // Escape regex metachars in function / property names
    string outStr;
    foreach (c; s)
    {
        if ("\\.+*?()|[]{}^$".canFind(c))
            outStr ~= "\\";
        outStr ~= c;
    }
    return outStr;
}

string escapeRcPath(string p)
{
    // rc.exe treats \t, \a, \n etc. in quoted paths as escapes.
    // Double every backslash so D:\Tests\app.manifest stays literal.
    return p.replace("\\", "\\\\");
}

string generateRc(Resource[] resources, string manifestPath, string projDir)
{
    string[] lines;
    foreach (r; resources)
    {
        string absRes = r.path.isAbsolute ? r.path : buildPath(projDir, r.path);
        lines ~= format!"%s %s \"%s\""(r.id, r.kind, escapeRcPath(absRes));
    }
    // Manifest always - every Podius app wants native theme
    if (manifestPath.length)
        lines ~= format!"1 24 \"%s\""(escapeRcPath(manifestPath));
    return lines.join("\n") ~ "\n";
}

string findRcExe()
{
    // rc.exe is in Windows SDK bin, usually not in PATH.
    // Scan C:\Program Files (x86)\Windows Kits\10\bin\<version>\x64\rc.exe
    // and the non-x86 Kits folder, pick highest version.
    string[] candidates;
    foreach (kitsRoot; [`C:\Program Files (x86)\Windows Kits\10\bin`,
                        `C:\Program Files\Windows Kits\10\bin`])
    {
        if (!exists(kitsRoot)) continue;
        foreach (entry; dirEntries(kitsRoot, SpanMode.shallow))
        {
            if (!entry.isDir) continue;
            string rcExe = buildPath(entry.name, "x64", "rc.exe");
            if (exists(rcExe)) candidates ~= rcExe;
        }
    }
    if (candidates.length == 0) return "";
    candidates.sort!((a, b) => a > b);
    return candidates[0];
}

bool compileRc(string rcPath, string resPath)
{
    string[] rcTools = ["rc"];
    string sdkRc = findRcExe();
    if (sdkRc.length) rcTools ~= sdkRc;

    foreach (rcTool; rcTools)
    {
        try  {
            auto res = execute([rcTool, "/fo", resPath, rcPath]);
            if (res.status == 0) return true;
            writeln(rcTool, " failed, trying next...");
            writeln(res.output);
        }
        catch (Exception) { /* not found, try next */ }
    }

    try   {
        auto res = execute(["windres", rcPath, "-O", "coff", "-o", resPath]);
        if (res.status == 0) return true;
        writeln(res.output);
    }
    catch (Exception) { /* windres not found */ }

    writeln("WARNING: neither rc.exe nor windres found. .rc written, .res not compiled.");
    return false;
}

string sha256Hex(string s)
{
    auto digest = sha256Of(s);
    string outStr;
    foreach (b; digest)
        outStr ~= format!"%02x"(b);
    return outStr;
}

int main(string[] args)
{
    string mainFile;
    bool doRun = false;
    bool doBuild = false;
    string outExe; // from -of= / --out=
    string[] extraDmdFlags; // from -df="..."

    foreach (a; args[1 .. $])  {
        if (a == "-run")
            doRun = true;
        else if (a == "-build")
            doBuild = true;
        else if (a.startsWith("-of="))
            outExe = a[4 .. $];
        else if (a.startsWith("--out="))
            outExe = a[6 .. $];

        else if (a.startsWith("-df=")) {
            string rest = a[4 .. $].strip().strip(`"`);
            foreach (part; rest.split(" ")) {
                if (part.length)
                    extraDmdFlags ~= part.strip(`"`);
            }

        } else if (a.startsWith("-"))  {
            writefln("Unknown flag: %s", a);
            return 1;
        } else if (mainFile.length == 0)
            mainFile = a;
    }

    if (mainFile.length == 0) {
        writeln("Usage: wings app.d -run | -build [-of=MyApp.exe]");
        return 1;
    }

    // Default to -run if neither given, like dmd -run habit
    if (!doRun && !doBuild) doRun = true;

    string cwd = getcwd();
    string appName = baseName(mainFile).stripExtension();
    if (outExe.length == 0) outExe = appName ~ ".exe";

    // Autodetect: copy mode if wings/ is next to app.d, else shared mode.
    // Copy mode: lib + res + ids all in ./wings/ (per-project copy).
    // Shared mode: lib via exe path, res + ids next to app.d (shared lib never overwritten).
    string exeDir = dirName(thisExePath());
    string projDir = dirName(absolutePath(mainFile));
    string localWingsDir = buildPath(projDir, "wings");
    bool copyMode = exists(localWingsDir);
    string wingsDir; // lib dir
    string resPath;
    string rcPath;
    string manifestPath;
    string hashPath;
    string resourceIdsPath;
    string resourceIdsModule;
    bool sharedIds = false;
    if (copyMode)  {
        wingsDir = localWingsDir;
        resPath = buildPath(wingsDir, "wings.res");
        rcPath = buildPath(wingsDir, "wings.rc");
        manifestPath = buildPath(wingsDir, "wings.manifest");
        hashPath = buildPath(wingsDir, "wings.resources.hash");
        resourceIdsPath = buildPath(wingsDir, "resource_ids.d");
        resourceIdsModule = "wings.resource_ids";
    
    } else  {
        wingsDir = buildPath(exeDir, "wings");
        resPath = buildPath(projDir, appName ~ ".res");
        rcPath = buildPath(projDir, appName ~ ".rc");
        manifestPath = buildPath(projDir, appName ~ ".manifest");
        hashPath = buildPath(projDir, appName ~ ".resources.hash");
        resourceIdsPath = buildPath(projDir, appName ~ "_resource_ids.d");
        resourceIdsModule = appName ~ "_resource_ids";
        sharedIds = true;
    }
    writeln(copyMode ? "Mode: copy (wings/ next to source)" : "Mode: shared (lib via exe path)");

    // 1. Collect resources from main file (scan=file mode from make_res.py)
    auto resources = collectResources([mainFile]);

    // Fail early with full path if a resource file is missing.
    // dmd/linker errors for missing .res give no hint which file is absent.
    bool missingResource = false;
    foreach (r; resources)
    {
        string absRes = r.path.isAbsolute ? r.path : buildPath(projDir, r.path);
        if (!exists(absRes))
        {
            writefln("ERROR: resource file not found: %s", absRes);
            writefln("       Referenced in %s as \"%s\"", mainFile, r.path);
            missingResource = true;
        }
    }
    if (missingResource)
    {
        writeln("Copy the missing file(s) next to your source file, then run again.");
        return 1;
    }

    // 2. Manifest - always generated from template in this file.
    //    Lib could also hold it in manifest.d, same template.
    string manifestText = MANIFEST_TEMPLATE.replace("{app_name}", appName);
    mkdirRecurse(wingsDir);
    std.file.write(manifestPath, manifestText);

    // 3. RC - resources + manifest 1 24
    string rcText = generateRc(resources, manifestPath, projDir);
    std.file.write(rcPath, rcText);
    writefln("Wrote %s", rcPath);

    // 4. Compile RC -> RES, skip if unchanged
    string newHash = sha256Hex(rcText);
    string oldHash = exists(hashPath) ? readText(hashPath).strip() : "";
    if (newHash == oldHash && exists(resPath))  {
        writeln("Resources unchanged, skipping rc.exe");
    } else  {
        if (compileRc(rcPath, resPath))
            writefln("Wrote %s", resPath);
        std.file.write(hashPath, newHash);
    }

    // 5. Generate resource_ids.d.
    // Copy mode: wings/resource_ids.d, immutable map, import wings.resource_ids.
    // Both modes: generated file calls wings.common.setWingsResourceIds()
    //   via shared static this(). Lib must provide:
    //     __gshared int[string] wingsResourceIds;
    //     void setWingsResourceIds(int[string] m) { wingsResourceIds = m; }
    //   and loaders must read wingsResourceIds in shared mode.
    string[] genLines;
    // Both modes use the same mechanism: generated file sets the global
    // via shared static this(). Loaders always read wingsResourceIds.
    // Copy mode: module wings.resource_ids, file in wings/.
    // Shared mode: module <app>_resource_ids, file next to source.
    // This keeps wings/common.d + wings/gdiplus.d mode-agnostic.
    genLines = [
        "// Generated by wings.exe - do not edit",
        "module " ~ resourceIdsModule ~ ";",
        "import wings.commons;",
        "",
        "shared static this()",
        "{",
        "    setWingsResourceIds([",
    ];
    foreach (r; resources)
    {
        string escaped = r.path.replace("\\", "\\\\");
        genLines ~= format!"        \"%s\": %s,"(escaped, r.id);
    }
    genLines ~= "    ]);";
    genLines ~= "}";
    genLines ~= "";
    // Back-compat: also keep immutable map name for old loaders that
    // still read resourceIdsByPath. New loaders should read wingsResourceIds.
    // (If your loaders already read wingsResourceIds only, delete the block below.)
    // Note: this immutable is per-generated-file, not shared state.
    std.file.write(resourceIdsPath, genLines.join("\n"));
    writefln("Wrote %s", resourceIdsPath);

    writefln("Done: %s resources", resources.length);
    foreach (r; resources)
        writefln("  %3s  %-20s %-6s %s", r.id, r.name, r.kind, r.path);


    // 6. Build with dmd - always link podius.res, no -version flag needed
    //    Debug (-run): -debug. Release (-build): -release -O
    string[] dmdArgs = ["dmd", "-I=" ~ dirName(wingsDir), "-I=" ~ projDir, "-m64", "-i", mainFile, resPath, "-of=" ~ outExe];
    if (sharedIds)
        dmdArgs ~= resourceIdsPath; // shared mode: ids file lives next to source, not in lib
    if (doRun && !doBuild)
        dmdArgs ~= "-debug"; // console stays, writeln works
    if (doBuild && !doRun)
    {
        dmdArgs ~= "-release";
        dmdArgs ~= "-O";
        // Release GUI only: no console. Same as
        // pragma(linkerDirective, "/subsystem:windows") +
        // pragma(linkerDirective, "/entry:mainCRTStartup"),
        // but NOT in resource_ids.d (that would hide console in debug too).
        // User can override with -df="-L/subsystem:console".
        dmdArgs ~= "-L/subsystem:windows";
        dmdArgs ~= "-L/entry:mainCRTStartup";
    }
    dmdArgs ~= extraDmdFlags;
    writefln("Running: %s", dmdArgs.join(" "));
    auto buildRes = execute(dmdArgs);
    write(buildRes.output);
    if (buildRes.status != 0)
    {
        writefln("dmd failed with status %s", buildRes.status);
        return buildRes.status;
    }

    // 7. Run if -run
    if (doRun)
    {
        writefln("Running %s ...", outExe);
        auto pid = spawnProcess([buildPath(cwd, outExe)]);
        return wait(pid);
    }
    return 0;
}
