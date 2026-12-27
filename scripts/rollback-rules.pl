#!/usr/bin/env perl
# Usage: rollback-rules.pl FILE <migration
#
# Part of rollback-guard.sh. Prints each operation of a migration that adds a
# rule to a table that already exists, such as NOT NULL, a constraint or a
# unique index. The old code does not know the rule, so its writes can fail.
# A table that the same migration creates is new to the old code, so rules on
# it are harmless.
#
# It is a best-effort reader of common migration forms, not a SQL parser. It can
# miss a rule and it can refuse a harmless file. The owner decides. Where it
# cannot tell which table an operation changes, it reports the operation.
#
# Known limits:
# - It does not read SQL that a DO block or a function builds from parts, such as
#   format() with the table and the rule as arguments.
# - It does not see a column of a domain type that carries a rule, such as
#   CREATE DOMAIN nonempty AS text NOT NULL, then ADD c nonempty.
# - It allows a foreign key from a new table, because most new tables have one.
#   Such a key can block a delete of the parent row or a change of the referenced
#   key, depending on its actions. ON DELETE CASCADE deletes the child rows
#   instead. Then roll forward, or drop the constraint by hand.
use strict;
use warnings;

my $file = shift // die "usage: rollback-rules.pl FILE\n";
my $text = do { local $/; <STDIN> } // '';
# Every other file is a program, with its SQL in strings.
my $is_sql = $file =~ /\.(?:sql|psql|pgsql|ddl)$/i;
my $hash_comments = $file =~ /\.(?:rb|py|exs?|php)$/i;

my (%new, @hits, @sql, @strings, $path_changes);

my $IDENT = qr/(?:"[^"]+"|`[^`]+`|[\w\$\x80-\xff]+)/;
my $TABLE = qr/$IDENT(?:\s*\.\s*$IDENT)*/;
# Every rule that Postgres accepts inline on a new column.
my $INLINE = qr/\b(?:not\s+null|check|references|unique|primary\s+key|exclude|generated\s+(?:always|by\s+default)\s+as)\b/i;
my $TABLE_RULE = qr/\badd\s+(?:constraint|check|foreign\s+key|unique|primary\s+key|exclude)\b/i;
my $AS_QUERY = qr/as\s+\(*\s*(?:select|with\s+(?:recursive\s+)?$IDENT\s+as)\b/i;
my $SET_NOT_NULL = qr/\bset\s+not\s+null\b/i;

# A quoted name travels as "<hex>", so nothing in it can look like SQL.
sub quoted { '"' . unpack('H*', shift) . '"' }
sub unquoted { pack 'H*', shift }

sub hit {
  my $h = join ' ', @_;
  $h =~ s/"([0-9a-f]+)"/'"' . unquoted($1) . '"'/ge;
  $h =~ s/\s+/ /g;
  push @hits, substr $h, 0, 160;
}

# Postgres folds a bare name to lowercase. The schema stays in the name, because
# audit.users and users are two tables.
sub table {
  my $name = shift;
  $name = join "\0", map { /^"(.*)"$/ ? unquoted($1) : /^`(.*)`$/ ? $1 : lc } split /\s*\.\s*/, $name;
  $name =~ s/^public\0//;
  return $name;
}

# After a change of the search path, a bare name can be a table in any schema.
# SET SCHEMA is another way to write that. ALTER TABLE ... SET SCHEMA matches
# too, which only refuses more.
sub is_new {
  my $name = shift;
  $path_changes //= $text =~ /search_path/i || grep { /\bset\s+(?:local\s+|session\s+)?schema\b/i } @sql;
  return !$path_changes && $new{$name};
}

# The statements of some SQL as [text, literals]. In the text, a literal is '',
# a comment is a space and a quoted name is hex, so every later search sees
# only words that Postgres reads as SQL. A quote that never closes stays as it is.
sub statements {
  my $s = shift;
  my (@out, @literals);
  my $text = '';
  my $end = sub { push @out, [$text, [@literals]]; $text = ''; @literals = () };
  # Postgres joins two literals with a line break between them, and the second
  # one keeps the kind of the first. So '\' can go on after an E'' string.
  my $escapes = 0;
  my $goes_on = sub { @literals && substr($text, -80) =~ /''\s*\n\s*$/ };
  my $literal = sub {
    if ($goes_on->()) { $literals[-1] .= shift }
    else { push @literals, shift; $text .= "''" }
  };
  pos($s) = 0;
  while (pos($s) < length $s) {
    # The first character picks the search. Each one alone could look for its
    # closing quote through the whole file, at every word.
    my $c = substr $s, pos($s), 1;
    if ($c =~ /\s/ && $s =~ /\G\s+/gc) { $text .= $& =~ /[\r\n]/ ? "\n" : ' ' }
    elsif ($c eq '-' && $s =~ /\G--[^\r\n]*/gc) { $text .= ' ' }
    elsif ($c eq '/' && $s =~ m{\G(/\*(?:[^*/]++|\*(?!/)|/(?!\*)|(?1))*+\*/)}gc) { $text .= ' ' }
    elsif (($c =~ /[eE]/ || ($c eq "'" && $escapes && $goes_on->())) && $s =~ /\G[eE]?'((?:[^'\\]++|\\.|'')*+)'/gcs) {
      my $value = $1;
      $value =~ s/\\[nrt]/ /g; $value =~ s/\\(.)/$1/gs; $value =~ s/''/'/g;
      $literal->($value);
      $escapes = 1;
    }
    elsif ($c eq "'" && $s =~ /\G'((?:[^']++|'')*+)'/gc) {
      (my $value = $1) =~ s/''/'/g;
      $literal->($value);
      $escapes = 0;
    }
    elsif ($c eq '$' && $s =~ /\G\$((?:[A-Za-z_\x80-\xff][\w\x80-\xff]*)?)\$(.*?)\$\1\$/gcs) { $literal->($2) }
    elsif ($c eq '"' && $s =~ /\G"((?:[^"]++|"")++)"/gc) { (my $name = $1) =~ s/""/"/g; $text .= quoted($name) }
    # A whole word, because $ can be a part of a name and starts no string there.
    elsif ($s =~ /\G[\w\x80-\xff][\w\$\x80-\xff]*/gc) { $text .= $& }
    else {
      pos($s)++;
      if ($c ne ';') { $text .= $c; next }
      # psql sends the lines after this one as rows, up to a line with only \.
      # and it still runs the rest of this line. Without that end, nothing goes.
      if ($is_sql && $text =~ /(?:^|\n)\s*copy\s+$TABLE\s*(?:\([^()]*\)\s*)?from\s+stdin\b/i) {
        my $at = pos $s;
        $s =~ s/\G([^\n]*\n)(?:.*?\n)??\\\.\r?(?:\n|\z)/$1/s;
        pos($s) = $at;
      }
      $end->();
    }
  }
  $end->();
  return @out;
}

# Literals are plain data in these statements. Anywhere else, such as in DO, in
# a function or after EXECUTE, a literal can be SQL that runs.
# A query only returns its literals, unless it gives one to a function, or psql
# takes the result with \gexec or \gset. A program and a body can run the result.
sub is_data {
  my ($statement, $in_body) = @_;
  $statement =~ s/^.*\b(?:begin|then|else|loop)\b//is if $in_body;
  return 0 if $statement =~ /(?:\b|_)exec(?:ute)?\b/i;
  if ($is_sql && !$in_body && $statement =~ /^\s*(?:select|with|values)\b/i) {
    return 0 if $text =~ /\\g(?:exec|set)\b/;
    while ($statement =~ /($IDENT)\s*(?=(\((?:[^()]++|(?2))*+\)))/g) {
      my ($name, $args) = ($1, $2);
      return 0 if $args =~ /''/ && $name !~ /^(?:values|in|as|materialized|select|from|where|and|or|not)$/i;
    }
    return 1;
  }
  return $statement =~ /^\s*(?:insert|update|delete|merge|comment|copy|alter\s+table|create\s+(?!(?:or\s+replace\s+)?(?:function|procedure)\b))\b/i;
}

# search_sql SQL: adds its statements, and the SQL in its literals, to @sql. Only
# a statement that surely runs makes a table new. The body of a function may
# never run, and a branch of a DO block may not either. IF NOT EXISTS proves
# nothing about the table. The bracket or the query keeps out prose, such as a
# docstring that says "create table users".
sub search_sql {
  my ($s, $in_body) = @_;
  for (statements($s)) {
    my ($text, $literals) = @$_;
    push @sql, $text;
    if (!$in_body && $text =~ /^\s*create\s+(?:unlogged\s+)?table\s+(?!if\s+not\b)($TABLE)\s*(?:\(|$AS_QUERY|partition\s+of\s+($TABLE)\s)/i) {
      # Old code that writes to an existing parent reaches its new partition.
      $new{table($1)} = 1 if !defined $2 || $new{table($2)};
    }
    next if is_data($text, $in_body);
    search_sql($_, 1) for @$literals;
  }
}

# Strings become a token, so that a bracket or a word in one never counts as
# code. Two literals side by side are one string, as in Python and Ruby.
sub clean_code {
  my $s = shift;
  my ($out, $joins) = ('', 0);
  while ($s =~ /\G(?:
      (?<heredoc><<[~-]?(?<q>["'`]?)(?<tag>[A-Za-z_]\w*)\k<q>(?<rest>[^\n]*)\n(?<body>.*?)\n[ \t]*\k<tag>\b)
    | (?<triple>"""(?<t1>.*?)"""|'''(?<t2>.*?)''')
    | (?<text>"(?<s1>(?:[^"\\]|\\.)*)"|'(?<s2>(?:[^'\\\n]|\\.)*)'|`(?<s3>[^`]*)`)
    | (?<comment>\/\*.*?\*\/|\/\/[^\n]*|\#[^\n]*)
    | (?<other>.)
  )/gsx) {
    my %m = %+;
    if (defined $m{comment}) {
      # In JavaScript a hash starts no comment, and in Ruby two slashes do not.
      my $keep = $m{comment} =~ /^#/ ? !$hash_comments : $hash_comments;
      $out .= $keep ? $m{comment} : ' ';
    } elsif (defined $m{other}) {
      $out .= $m{other};
    } else {
      my ($value) = grep { defined } @m{qw(body t1 t2 s1 s2 s3)};
      # "int\nNOT NULL" must not read as the word nNOT.
      $value =~ s/\\[nrt]/ /g;
      if ($out =~ /\x01(\d+)\x01\s*(?:\\\s*|\+\s*)?$/) {
        $strings[$1] .= $value;
      } else {
        push @strings, $value;
        $out .= "\x01$#strings\x01";
      }
      $out .= $m{rest} . "\n" if defined $m{heredoc};
    }
  }
  return $out;
}

# The end of the call that starts at $from: the line end outside all brackets.
# A line that ends in a comma or a backslash goes on. A bracket that never
# closes takes the rest of the file.
sub call_end {
  my ($s, $from) = @_;
  my ($depth, $last) = (0, '');
  for (my $i = $from; $i < length $s; $i++) {
    my $c = substr $s, $i, 1;
    if ($c =~ /[(\[{]/) { $depth++ }
    elsif ($c =~ /[)\]}]/) { return $i if --$depth < 0 }
    elsif ($depth == 0 && ($c eq ';' || ($c eq "\n" && $last !~ /[,\\]/))) { return $i }
    $last = $c if $c =~ /\S/;
  }
  return length $s;
}

# The table of a call: the first argument, or the second where Alembic takes a
# constraint or index name first. Undefined when it is not a plain name.
sub call_table {
  my ($name, $args) = @_;
  return undef if $args =~ /\bschema\s*[=:]/;
  $args =~ s/\bop\.f\(\s*(\x01\d+\x01)\s*\)/$1/g;
  my $value = qr/(?:\x01(\d+)\x01|:(\w+))/;
  my $named_first = $name =~ /^create_(?!table)/i;
  return undef unless $named_first
    ? $args =~ /^\s*\(?\s*(?:None|\x01\d+\x01)\s*,\s*$value/
    : $args =~ /^\s*\(?\s*$value/;
  return defined $1 ? $strings[$1] : $2;
}

my $code = '';
if ($is_sql) {
  search_sql($text);
} else {
  $code = clean_code($text);
  search_sql($_) for @strings;
  push @sql, split /;/, $code;
}

# Take out what creates a table, with its block, and remember its name.
while ($code =~ /\b(?:create_table|create_join_table|create\s+table\b|CreateModel)/g) {
  my ($from, $args_from) = ($-[0], $+[0]);
  my $end = call_end($code, $args_from);
  my $args = substr $code, $args_from, $end - $args_from;
  my $name = substr($code, $from, 12) eq 'create_table' ? call_table('create_table', $args) : undef;
  $new{$name} = 1 if defined $name && $args !~ /\b(?:if_not_exists|force)\b/;
  if ($args =~ /\bdo\b\s*(?:\|[^|]*\|)?\s*$/) {
    my $line = rindex($code, "\n", $from) + 1;
    my ($indent) = substr($code, $line) =~ /^([ \t]*)/;
    # Without the matching end, the block stays in and can only refuse more.
    $end = $end + $+[0] if substr($code, $end) =~ /\n$indent(?=end\b)/;
  }
  substr($code, $from, $end - $from) = ' ';
  pos($code) = $from;
}

my $RULE_CALL = qr/\b(?:add|create)_(?:check_constraint|foreign_key|unique_constraint|primary_key|exclude_constraint|exclusion_constraint)\b/;
while ($code =~ /\b((?:add|create|alter)_\w+)/g) {
  my ($from, $args_from, $name) = ($-[0], $+[0], $1);
  my $end = call_end($code, $args_from);
  my $args = substr $code, $args_from, $end - $args_from;
  my $table = call_table($name, $args);
  if (defined $table && is_new($table)) {
    substr($code, $from, $end - $from) = ' ';
    pos($code) = $from;
    next;
  }
  hit($name) if $name =~ /^$RULE_CALL$/;
  hit($name) if $name eq 'add_timestamps' && $args !~ /\bnull:\s*true\b/;
  hit($name, $1) if $name =~ /^add_/
    && $args =~ /(\bforeign_key:\s*(?!false\b|nil\b)|\b(?:ForeignKey|CheckConstraint|Computed|Identity)\s*\(|:virtual\b|:primary_key\b)/;
}
# What is left changes an existing table, whatever the call is named.
hit($1) while $code =~ /(\b(?:unique|primary_key)\s*(?::|=>|=)\s*(?!false\b|nil\b|None\b)\S+)/gi;
hit($1) while $code =~ /(\bnull:\s*false\b|\bnullable\s*=\s*false\b)/gi;

for my $statement (@sql) {
  if ($statement =~ /\bcreate\s+unique\s+index\b(.*)/is) {
    my $rest = $1;
    my $known = $rest =~ /\bon\s+(?:only\s+)?($TABLE)/i && is_new(table($1));
    hit('CREATE UNIQUE INDEX') unless $known;
  }
  my ($before, @alters) = split /\balter\s+table\b/i, $statement;
  # ALTER DOMAIN, or a piece of SQL that a program puts together.
  hit($&) if ($before // '') =~ /$TABLE_RULE|$SET_NOT_NULL|\badd\s+column\b.*?$INLINE/is;
  for my $rest (@alters) {
    if ($rest =~ s/^\s+(?:if\s+exists\s+)?(?:only\s+)?($TABLE)//i) {
      next if is_new(table($1));
    }
    hit($&) if $rest =~ /$TABLE_RULE|\badd\b.*?$INLINE/is;
    hit($&) if $rest =~ $SET_NOT_NULL;
    # rollback-guard.sh looks for this too, but it cannot see past a comment.
    hit($&) if $rest =~ /\balter\s+(?:column\s+)?$IDENT\s+(?:set\s+data\s+)?type\b/i;
  }
}

print "$_\n" for @hits;
