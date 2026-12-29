---
port: swift
route: guides/querying-and-filtering
title: Querying and filtering
description: Choose a target and handle missing or ambiguous results.
sidebar:
  label: Querying and filtering
  group: Guides
  order: 6
tableOfContents: true
---

`Server.hasSession` checks existence. It lists the server's sessions and
matches the argument against each exact name or ID, so the
[attach program](../attaching-to-tmux/) passes the bare name `"work"`;
`hasSession("=work")` would look for a session named `=work`. The program
reports an absent session and leaves the server running. An existence check
does not return a session handle or reserve the session against changes by
another client.

<a id="filling-in-the-rest-of-the-cardinality-table"></a>

## Require exactly one match

[Attaching to tmux](../attaching-to-tmux/) provides the complete Swift program
and its setup. It searches an existing server for `work`, prints the name and
reports an absent session. It leaves the borrowed server running.

For a more general predicate, decide whether zero or several results are valid
before indexing a collection. Keep lookup and command failures visible: another
client can change the server between a read and the operation using its result.

<a id="declarative-filters-that-travel-beyond-python-and-typescript"></a>

## Declarative filters

[Filtering and queries](/concepts/queries/) describes this port's query APIs,
accepted fields and result-count contracts. Use that contract when storing a
query in configuration.

## Case-insensitive matching

Choose case handling explicitly when your query needs it. The attach program
uses exact case because the intended session is named `work`.

## Push the filter into tmux, or read once and filter locally

A tmux-side filter reduces returned rows; a captured collection can answer
several local queries from one read. Neither reserves the result. Check
unexpectedly empty format values before assuming that an object does not exist.
