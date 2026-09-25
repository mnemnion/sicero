# \[sic\]ero


> We're seeing levels of _lorem ipsum_ which shouldn't be possible.

This is `[sic]ero`, a weirdly specific yet delightful tool.  It takes
text, and lorem ipsum-ifies it, one word at a time.  Only Latin letters
are eligible, and **CapitalIzation** is rigorously respected.


## I want!

You shall have!

```sh
git clone https://github.com/mnemnion/sicero
cd sicero
zig build -Doptimize=ReleaseSafe && cp zig-out/bin/sicero ~/bin
```


### I don't have Zig 😔

[Get it]!  Andrew won't bite you![^1]

[Get it]: https://ziglang.org/download


## Quid nunc, plebeie?

Did you ever need to perfectly maintain the format of text while
scrubbing all semblance of meaning from it?  No?  Well do you want
to?

We do URLs: <https://triumph.constantine.forum.example.it>

We do, code blocks:

```zig
const Options = struct {
    seed: ?u64 = null,
    path: ?[]const u8 = null,
    action: enum { transform, help, version } = .transform,
};

fn parseArgs(args: []const []const u8) !Options {
    var options: Options = .{};
    var positional = false;
    var have_path = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (!positional and std.mem.eql(u8, arg, "--")) {
            positional = true;
        } else if (!positional and (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h"))) {
            options.action = .help;
        } else if (!positional and std.mem.eql(u8, arg, "--version")) {
            options.action = .version;
        } else if (!positional and std.mem.eql(u8, arg, "--seed")) {
            i += 1;
            if (i == args.len) return error.MissingSeed;
            options.seed = std.fmt.parseInt(u64, args[i], 10) catch return error.InvalidSeed;
        } else if (!positional and arg.len > 1 and arg[0] == '-') {
            return error.UnknownOption;
        } else {
            if (have_path) return error.TooManyFiles;
            have_path = true;
            options.path = if (std.mem.eql(u8, arg, "-")) null else arg;
        }
    }
    return options;
}
```

We do tables:

| Fruit       | Dish     | Sum |
| ----------- | -------- | --- |
| apple       | pie      | 2   |
| apple sauce | jar      | 10  |
| quince      | preserve | 3   |

_Machs nicht_, Citizen.  Your text is lorem and it deserves to be
ipsum'ed upon, good and hard.


## What have you done

Uh, I [wrote a spec], that's what programming is now.  Duh.

It's weighted triples of the complete works of Cicero, taking unique
words a paragraph at a time, ignoring a list of English function words
which are free squares for the model, does a beam search, selecting
randomly amongst the best fits.

Late period GOFAI, early ML, somewhere in there.  Markov Cheney on the
Appian Way.  Summat.

[wrote a spec]: /plan/sicero.md


## Why though

Weirdly specific reasons.  Patience, that one isn't a gimmick.


## Why would I, a less weirdly specific person, install this

Might come in handy.

Realistically you can pipe source code through it and giggle.  Is that
not enough?  Are you not **Entertained**?


## LLMs make me a sad / angery, they are bad fr yr teef owo

Can't relate.

[^1]: I cannot actually promise this.


