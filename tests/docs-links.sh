#!/usr/bin/env bash
# Fails on a relative link to a file that git does not track, and on a #heading
# that the target file does not have. It checks every tracked Markdown file and
# llms.txt. It opens no web link. Needs git and perl.
# shellcheck disable=SC2016 # The backticks belong to Markdown.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# A git hook sets these. The git commands below would then use the wrong repo.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

cat >"$WORK/links.pl" <<'PERL'
use strict; use warnings; use utf8;
use open qw(:std :encoding(UTF-8));
use Encode qw(decode);

# git gives the names, because a Mac also finds a file whose case is wrong.
my @files = map { decode("UTF-8", $_) } split /\0/, do { local $/; open my $git, "-|:raw", qw(git ls-files -z) or die; <$git> };
my (%file, %dir);
for my $path (@files) {
  $file{$path} = 1;
  my $parent = $path;
  $dir{$parent} = 1 while $parent =~ s{/[^/]*\z}{};
}
$dir{""} = 1;

# Blanks a part and keeps its line breaks, so every line number stays right.
sub blank { my $text = shift; $text =~ s/[^\n]//g; $text }

# One line without code blocks and comment blocks. A quote is a document of its
# own, so it gets a state of its own.
sub state { return {fence => "", comment => 0, paragraph => 0, items => [], quote => undef} }
sub line {
  my ($state, $line) = @_;
  if ($state->{fence}) {
    my $mark = quotemeta substr $state->{fence}, 0, 1;
    my $length = length $state->{fence};
    $state->{fence} = "" if $line =~ /^\s*(?:$mark){$length,}\s*$/;
    return "";
  }
  if ($state->{comment}) {
    return "" unless $line =~ s/^.*?-->//;
    $state->{comment} = 0;
    return $line;
  }
  if ($line !~ /\S/) {
    @$state{qw(paragraph quote)} = (0, undef);
    return "";
  }
  # Four spaces make a code block only where no paragraph goes on, and inside a
  # list they count from the text of the item. So items holds those columns.
  my $items = $state->{items};
  my $column = length(($line =~ /^( *)/)[0]);
  my $rule = $line =~ /^\s*([-*_])(?:\s*\1){2,}\s*$/;
  my $block = $rule || $line =~ /^\s*(?:\#{1,6}\s|>|[-*+]\s|\d{1,9}[.)]\s|`{3}|~{3})/;
  my $left = 0;
  while (@$items && $column < $items->[-1] && ($block || !$state->{paragraph})) {
    pop @$items;
    $left = 1;
  }
  my $limit = 4 + ($items->[-1] // 0);
  return "" if !$state->{paragraph} && $column >= $limit;
  # Inside a paragraph, a new numbered list has to start with 1.
  $block = 0 if $state->{paragraph} && !$left && $line =~ /^\s*(?!0*1[.)])\d{1,9}[.)]\s/;
  my $rest = $line;
  while ($block && !$rule && $column < $limit && $rest =~ s/^(\s*(?:[-*+]|\d{1,9}[.)]))(\s+|$)//) {
    my ($marker, $gap) = ($1, $2);
    $marker =~ s/^\s+//;
    $column += length $marker;
    # Five spaces or more after the marker start a code block in the item.
    my $code = length $gap > 4;
    push @$items, $column + ($code || $gap eq "" ? 1 : length $gap);
    @$state{qw(paragraph quote)} = (0, undef);
    return "" if $code && $rest =~ /\S/;
    $column += length $gap;
    $limit = 4 + $items->[-1];
  }
  if ($column < $limit && $rest =~ s/^\s*> ?//) {
    my $mark = substr $line, 0, length($line) - length $rest;
    $state->{quote} //= state();
    my $inside = line($state->{quote}, $rest);
    # A paragraph in a quote goes on in a line without the mark.
    $state->{paragraph} = $state->{quote}{paragraph};
    return $inside eq "" ? "" : $mark . $inside;
  }
  $state->{quote} = undef if $block || !$state->{paragraph};
  if ($rest =~ /^\s*<!--(?!.*-->)/) {
    @$state{qw(paragraph comment)} = (0, 1);
    $line =~ s/<!--.*/\x01/;
    return $line;
  }
  $state->{paragraph} = !$rule && $rest =~ /\S/ && $rest !~ /^\s*\#{1,6}\s/;
  if ($rest =~ /^\s*(`{3,}(?=[^`]*$)|~{3,})/) {
    @$state{qw(paragraph fence)} = (0, $1);
    return "";
  }
  return $line;
}

# Text without front matter, code blocks and comments. GitHub makes no link or
# heading from those.
sub markdown {
  my ($path) = @_;
  open my $in, "<", $path or die "docs-links: cannot read $path: $!\n";
  my $text = do { local $/; <$in> } // "";
  $text =~ s/\r\n/\n/g;
  $text =~ s/\A(---\n.*?\n---\n)/blank($1)/se;
  my ($state, @lines) = (state());
  for my $line (split /\n/, $text, -1) {
    1 while $line =~ s/^([ >*+\-\d.)]*)\t/$1 . " " x (4 - length($1) % 4)/e;
    push @lines, line($state, $line);
  }
  $text = join "\n", @lines;
  # A comment inside a paragraph ends with it. Without this limit, one that never
  # closes would hide the links up to the next comment. The mark holds the place,
  # because GitHub keeps the space before a comment in a heading. slug() drops it.
  $text =~ s/(<!--(?:(?!\n[ \t]*\n).)*?-->)/"\1" . blank($1)/gse;
  return $text;
}

# Only names that a heading or a path may hold. Another one stays as it is, so
# its link fails, and nobody misses it.
my %entity = (amp => "&", lt => "<", gt => ">", quot => '"', apos => "'", nbsp => "\x{a0}",
  copy => "\x{a9}", reg => "\x{ae}", trade => "\x{2122}", hellip => "\x{2026}", ndash => "\x{2013}",
  mdash => "\x{2014}", larr => "\x{2190}", rarr => "\x{2192}", times => "\x{d7}", middot => "\x{b7}");
sub entity {
  my ($name) = @_;
  return chr hex $1 if $name =~ /^\#x([0-9a-f]{1,6})$/i;
  return chr $1 if $name =~ /^\#(\d{1,7})$/;
  return $entity{$name} // "&$name;";
}
# Markdown reads a backslash and an entity in one pass, so \&amp; stays &amp;.
sub unescape { my $text = shift; $text =~ s/\\([[:punct:]])|&(\#?\w+);/$1 \/\/ entity($2)/gea; $text }

# Every attribute of every tag, as [offset, name, value]. A quoted value can hold
# a > or the name of another attribute, so this reads each tag from its start.
sub attributes {
  my ($text) = @_;
  my @found;
  while ($text =~ /<[a-z][\w-]*(?=[\s\/>])((?:"(?:(?!\n[ \t]*\n)[^"])*"|'(?:(?!\n[ \t]*\n)[^'])*'|[^"'>])*)>/gi) {
    my ($start, $inside) = ($-[1], $1);
    while ($inside =~ /([^\s"'>\/=]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/g) {
      my ($at, $name, $value) = ($-[0], lc $1, $2 // $3 // $4);
      $value =~ s/&(\#?\w+);/entity($1)/ge;
      $value =~ s/^\s+|\s+$//g;
      push @found, [$start + $at, $name, $value];
    }
  }
  return @found;
}

my $code = qr/(?<![`\\])(`+)(?!`)((?:(?!\n[ \t]*\n).)+?)(?<!`)\g{-2}(?!`)/s;

# The rules of GitHub: take the rendered text, make it lowercase, drop all but
# letters, digits, marks, underscores, hyphens and spaces, and turn each space
# into a hyphen. A second heading with the same result gets -1, then -2.
sub slug {
  my ($text) = @_;
  my @code;
  # Before the parts go: GitHub keeps the space next to an image as a hyphen.
  $text =~ s/^\s+|\s+$//g;
  $text =~ s/$code/push @code, $2; "\0" . $#code . "\0"/ge;
  $text =~ s/!\[[^\]]*\]\([^)]*\)//g;
  $text =~ s/\[([^\]]*)\](?:\([^)]*\)|\[[^\]]*\])/$1/g;
  $text =~ s/<[^>]*>//g;
  $text =~ s/(?<![\p{L}\p{N}_])(_{1,2})(?=\S)(.+?)(?<=\S)\1(?![\p{L}\p{N}_])/$2/g;
  # After the tags go, because &lt;app&gt; is text. Code shows an entity as it is.
  $text =~ s/&(\#?\w+);/entity($1)/ge;
  $text =~ s/\0(\d+)\0/$code[$1]/g;
  $text = lc $text;
  $text =~ s/[^\p{L}\p{M}\p{N}\p{Pc}\- ]//g;
  $text =~ tr/ /-/;
  return $text;
}

my %anchors;
sub anchors {
  my ($path) = @_;
  return $anchors{$path} if $anchors{$path};
  my ($text, %seen, %count) = (markdown($path));
  while ($text =~ m{
      ^[ ]{0,3}\#{1,6}[ \t]+(.*?)(?:[ \t]+\#+)?[ \t]*$
    | ^(?![ \t]*(?:[-*+>|#]|\d+[.)]))[ ]{0,3}(\S.*)\n[ ]{0,3}(?:=+|-+)[ \t]*$
    | <h[1-6]\b[^>]*>((?s:.*?))</h[1-6]>
  }gmx) {
    my $base = slug($1 // $2 // $3);
    my $name = $base;
    $name = $base . "-" . ++$count{$base} while $seen{$name};
    $seen{$name} = 1;
  }
  $text =~ s/$code/blank($&)/ge;
  # GitHub makes these ids lowercase. A link finds them in either case.
  for (attributes($text)) {
    my (undef, $name, $value) = @$_;
    $seen{$value} = $seen{lc $value} = 1 if $name =~ /^(?:id|name)$/ && $value ne "";
  }
  return $anchors{$path} = \%seen;
}

my ($links, $bad) = (0, 0);
sub check {
  my ($path, $line, $target) = @_;
  return if $target =~ m{^(?:[a-z][a-z0-9+.-]*:|//)}i;
  $links++;
  my $error = sub { print "$path:$line links to $target. $_[0]\n"; $bad = 1; };
  # CommonMark still makes a link of [text](), and it leads back to its own page.
  return $error->("The target is empty.") if $target eq "";
  my ($to, $anchor) = $target =~ /^([^#]*)(?:#(.*))?$/s;
  $to =~ s/\?.*//s;
  for ($to, $anchor) {
    next unless defined;
    utf8::encode($_); s/%([0-9A-Fa-f]{2})/chr hex $1/ge; $_ = decode("UTF-8", $_);
  }
  my $found = $path;
  if ($to ne "") {
    my @parts = $to =~ m{^/} ? () : split m{/}, $path;
    pop @parts;
    for my $part (split m{/}, $to) {
      next if $part eq "" || $part eq ".";
      if ($part ne "..") { push @parts, $part; next; }
      return $error->("That is outside the repo.") unless @parts;
      pop @parts;
    }
    $found = join "/", @parts;
    return $error->("Git tracks no such file or folder.") unless $file{$found} || $dir{$found};
    return $error->("That is a file, so no slash belongs after it.") if $to =~ m{/\z} && !$dir{$found};
  }
  return if !defined $anchor || $anchor eq "";
  if ($found !~ /\.md$/) {
    $error->("Only a Markdown file has headings.") unless $file{$found} && $anchor =~ /^L\d+(?:-L\d+)?$/;
    return;
  }
  $error->("$found has no such heading.") unless anchors($found)->{$anchor};
}

my @docs = grep { /\.md$/ || $_ eq "llms.txt" } @files;
# An empty list would check nothing and pass.
die "docs-links: git tracks no Markdown file here.\n" unless @docs;
for my $path (@docs) {
  my $text = markdown($path);
  $text =~ s/$code/blank($&)/ge;
  my @targets;
  while ($text =~ m{
      \]\(\s*(?:<([^>\n]*)>|((?:[^\s()\\]|\\.|(?&nested))*))(?:\s+(?:"[^"]*"|'[^']*'|\([^)]*\)))?\s*\)
    | ^[ ]{0,3}\[[^\]\n]+\]:[ \t]*(?:\n[ \t]*)?(?:<([^>\n]*)>|(\S+))
      (?(DEFINE)(?<nested>\((?:[^\s()\\]|\\.|(?&nested))*\)))
  }gmx) {
    push @targets, [$-[0], unescape($1 // $2 // $3 // $4)];
  }
  for (attributes($text)) {
    my ($at, $name, $value) = @$_;
    if ($name eq "srcset" && $value ne "") {
      # A comma inside a URL belongs to it. Only one at its end or after a size
      # starts the next URL.
      push @targets, [$at, $1] while $value =~ /\G[\s,]*([^\s,](?:\S*[^\s,])?)(?:\s+[^,]*)?(?:,|$)/g;
    } elsif ($name =~ /^(?:href|src|srcset)$/) {
      push @targets, [$at, $value];
    }
  }
  for (sort { $a->[0] <=> $b->[0] } @targets) {
    my ($at, $target) = @$_;
    check($path, 1 + (substr($text, 0, $at) =~ tr/\n//), $target);
  }
}
printf "%d relative links in %d files checked.\n", $links, scalar @docs unless $bad;
exit $bad;
PERL

fail() { echo "FAIL: $*" >&2; exit 1; }
check() { (cd "$1" && perl "$WORK/links.pl"); }

# A checker that finds nothing looks the same as good docs, so it first has to
# pass and fail on files with known links.
mkdir -p "$WORK/repo/docs"
cd "$WORK/repo"
git init -q .
echo x >"docs/a file.txt"
echo x >"docs/a(1).txt"
echo x >"docs/b(c(d)).txt"
echo x >docs/my_file.txt
cat >docs/other.md <<'MD'
---
name: not a heading
---
# The `app-database.sh` & `<app>`'s _first_ step, v1.2!
## Same
## Same
## snake_case name ##
Under
-----
<a id="by-hand"></a>
## [Linked](x.txt) — text
## Über uns
## Logo ![x](x.txt)
## Note <!-- why -->
## Fish &amp; Chips
## `a&amp;b`
<a name='single'></a>
```md
## In a block
```
MD
sed -i.bak 's/(x.txt)/(other.md)/g' docs/other.md && rm docs/other.md.bak
cat >README.md <<'MD'
# Top
[a](docs/other.md#the-app-databasesh--apps-first-step-v12) [b](docs/other.md#same) [c](docs/other.md#same-1)
[d](docs/other.md#snake_case-name) [e](docs/other.md#under) [f](docs/other.md#by-hand) [g](docs/other.md#linked--text)
[h](docs/other.md#%C3%BCber-uns) [i](#top) [j](docs) [k](docs/) [l](<docs/a file.txt>) [m](docs/a%20file.txt "title")
[n](https://example.com/none#x) [o](mailto:a@example.com) [p](/docs/other.md) [q](docs/a%20file.txt#L1)
[s](docs/other.md#logo-) [t](docs/other.md#note-)
`[code](none.md)` <!-- [comment](none.md) --> <img src="docs/other.md">
1. A list
   ```sh
   [block](none.md)
   ```
[r]: docs/other.md#same
[u]:
  docs/other.md
[v](docs/my\_file.txt) [w](docs/a\(1\).txt) [x](docs/other.md#fish--chips) [y](docs/other.md#single)
[z](docs/other.md#aampb) <img src='docs/other.md' alt="a > b, src='none.md'">
<img srcset="docs/other.md 1x, docs/a%20file.txt 2x,docs/my_file.txt">

    [indented code](none.md)

- A list

      [indented code in a list](none.md)

After the list.

    [indented code](none.md)

-     [indented code after a marker](none.md)

        [more of it](none.md)
1.     [indented code after a marker](none.md)
- -     [indented code after two markers](none.md)
-		[indented code after tabs](none.md)

>     [indented code in a quote](none.md)
>
> - A list
>
>       [indented code in a list in a quote](none.md)
> ```md
> [block](none.md)
> ```

- >     [indented code in a quote in a list](none.md)

<!-- A comment

[comment](none.md)
-->

[aa](docs/b(c(d)).txt) [ab](docs/b\(c\(d\)\).txt)
MD
git add -A
check . >"$WORK/out" || { cat "$WORK/out" >&2; fail "refused good links"; }
echo "ok - every kind of good link passes"

broken() { # broken LINE REASON
  printf '# Top\n\n%s\n' "$1" >README.md
  if check . >"$WORK/out"; then fail "accepted $1"; fi
  grep -qF "README.md:3 links to " "$WORK/out" || { cat "$WORK/out" >&2; fail "gave the wrong place for $1"; }
  grep -qF "$2" "$WORK/out" || { cat "$WORK/out" >&2; fail "gave another reason for $1"; }
}
broken '[a](none.md)' 'no such file'
broken '[a](Docs/other.md)' 'no such file'
broken '[a](../other.md)' 'outside the repo'
broken '[`a`](none.md "title")' 'no such file'
broken '[a]: none.md' 'no such file'
broken '<a href="none.md">a</a>' 'no such file'
broken '<source srcset="none.svg">' 'no such file'
broken '[a](#none)' 'no such heading'
broken '[a](docs/other.md#same-2)' 'no such heading'
broken '[a](docs/other.md#Same)' 'no such heading'
broken '[a](docs/other.md#in-a-block)' 'no such heading'
broken '[a](docs/other.md#name-not-a-heading)' 'no such heading'
broken '[a](docs#top)' 'Only a Markdown file'
broken "<a href='none.md'>a</a>" 'no such file'
broken '<a href=none.md>a</a>' 'no such file'
broken '<a title="a > b" href="none.md">a</a>' 'no such file'
broken '<img src="docs/other.md" srcset="none.svg">' 'links to none.svg'
broken '<img srcset="docs/other.md 1x, none.svg 2x">' 'links to none.svg'
broken '<source srcset=" none.svg">' 'links to none.svg'
broken '<a href="">a</a>' 'The target is empty'
broken '[a]()' 'The target is empty'
broken '[a](<>)' 'The target is empty'
broken '[a](docs/other.md/)' 'no slash belongs after it'
broken $'[a]:\n  none.md' 'no such file'
broken '[a](docs/other.md#a--b)' 'no such heading'
broken '[a](none(a(b)).md)' 'links to none(a(b)).md'
broken '[a](none(a(b(c))).md "title")' 'links to none(a(b(c))).md'
# Each of these looks like indented code, and GitHub makes a link of it.
broken_at() { # broken_at LINE TEXT
  printf '# Top\n\n%s\n' "$2" >README.md
  if check . >"$WORK/out"; then fail "accepted $2"; fi
  grep -qF "README.md:$1 links to none.md" "$WORK/out" || { cat "$WORK/out" >&2; fail "gave the wrong place for $2"; }
}
broken_at 4 $'A paragraph\n    [a](none.md)'
broken_at 5 $'- A list\n\n    [a](none.md)'
broken_at 5 $'10. A list\n\n       [a](none.md)'
broken_at 7 $'- A list\n  - A second one\n\n    [b](docs/other.md)\n      [a](none.md)'
broken_at 6 $'- A list\nthat goes on\n\n    [a](none.md)'
broken_at 6 $'<!--\n\n    -->\n[a](none.md) <!-- b -->'
broken_at 6 $'Text <!--\n\n    -->\n[a](none.md)\n\n<!-- b -->'
broken_at 5 $'Text <!--\n\n[a](none.md)\n\n-->'
broken_at 5 $'> Text <!--\n>\n> [a](none.md)\n>\n> -->'
broken_at 3 '-    [a](none.md)'
broken_at 3 '>    [a](none.md)'
broken_at 4 $'> A quote\n>     [a](none.md)'
broken_at 4 $'> A quote\n    [a](none.md)'
broken_at 4 $'A paragraph\n2.     [a](none.md)'
broken_at 5 $'> ```\n> A block that ends with its quote\n[a](none.md)'
touch docs/new.md
broken '[a](docs/new.md)' 'no such file'
echo "ok - a missing file, a wrong case, a missing heading and an empty target fail, with file and line"

check "$ROOT" || fail "the docs have broken links"
echo "all docs-links tests passed"
