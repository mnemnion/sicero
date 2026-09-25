# [sic]ero


This is lorem ipsum on crack.

The goal is to take a stream of text, and replace all the Latin letters
in it with Latin words of the same grapheme width, leaving everything
else alone.  I'm working on a reflow program, `[redacted]`, and I don't
want to include the actual sample paragraphs when I release it: so why
not over-engineer a solution?

We're going to stitch together a few Weird Tricks to get a decent
result.  We begin with Cicero: all of it.  Make it into stemmed triples,
and bag up all the unique words, map the stems to all the variants.
Normalized to lowercase.

Then a paragraph at a time, we find the unique "English" words, ignoring
a blacklist of function words so those stay flexible, and try and find a
beam-search translation which balances probability of occurrence in the
Canon with a penalty for choices we've already made.  The choice penalty
should decay, but follow the whole document, it's unique English we
reset each 'chunk'.  The capitalization exactly follows the English, I
mean exactly because it's letter for letter so SpOnGeBoB is something we
can do exactly to whatever unfortunate Latin word gets brutalized thus.


## Mandatory

Has to:

 - Replace "words" so long as they're Latin lettered in the extended
   sense
 - With a string of identical grapheme width
 - With the same capitalization
 - Replacing nothing else
 - Without perceptual lag of any kind


## Nice

I want it to look good: occasionally quote a real fragment, make funny
stuff Cicero almost said, not be repetitive.  But it's a nonsense
generator, there are a lot of ways to get this effect.

What seems good to me is a beam search, but not carried out to
completion, just get a nice set of candidates and stochastically sample.
Lorem ipsum is somewhat repetitive after all, much more than this will
be: but the best fit, every time, probably an overfit.

It's an art project, fundamentally.  But it's one where we do want to
put in the effort to model "Cicero space" and project our English prose
onto it.  It's the regions of local cogency which will truly give it
the flavor we need it to marinate in.


## Basic Flow

Like this:

        paragraph
          → tokenize
          → identify function words
          → construct equality classes for remaining source words
          → construct length constraints
          → constrained stochastic decode
          → discard bindings
          → next paragraph


### And This

```txt
state = (stem(w[i-2]), stem(w[i-1]))

candidate:
    surface word w
    where len(w) == required[i]

transition score:
    P(stem(w) | previous two stems)

emission-ish score:
    P(surface(w) | stem(w))
```


## Function Words

[This list] seems basically fine.  It was constructed in a certain way
(as you'll see visiting it) and for our purposes interior apostrophes
are unbreakable.  So we count them as a letter, thus we need to
'rehydrate' `he` and `he'll`, and drop `'ll` from the list.

[This list]: https://web.archive.org/web/20160423092214/http://www.viviancook.uk/Words/StructureWordsList.htm


## Plan of Action

Use whatever tech is most convenient to assemble the data, so long as
the final binary is written in Zig.  We'll use `zg` to determine the
width of words by grapheme.
