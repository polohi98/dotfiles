---
name: reverse-api
description: Turn a website into an API client from the traffic that the `browser` tool records in Helium. Use when the user wants a script, client, or API for a site that has no public API for the task.
---

# Reverse API

If the site has an official API that covers the task, tell the user and stop.

## 1. Capture

Call `browser` once with `har: true`, the start `url`, and a goal that makes the site load every kind of data the client must return: run the search, open one result, and go to page 2. Each call records its own file, so do the whole task in one call.

If the site answers with "Access Denied", a captcha, or a blank page, its bot protection refused Helium. Stop, and tell the user which site refused and that this tool cannot reach it.

Done when the wanted data is in a response body. This check keeps headers and cookies, which are live credentials, out of the conversation:

```bash
jq -r --arg want '<text seen on the page>' '.log.entries[] | select(.response.content.text // "" | contains($want)) | "\(.request.method) \(.response.status) \(.request.url | split("?")[0])"' <har path>
```

If nothing matches, or only the HTML document does, the server rendered the first view. Capture again with a goal that loads more data after it, such as a new search or the next page. If the data still comes only as HTML, tell `reverse_api` to parse the HTML.

## 2. Generate

Call `reverse_api` with the `run_id`, the endpoints from step 1, and a new folder in the user's project. Match the project's language.

## 3. Verify

Read the client before you run it, because a model wrote it from a site's content. Then run it with the command in its `README.md`. Make later changes in the folder yourself, with the HAR as the reference.

Done when every function of the client returns correct data for two different kinds of input that were not in the capture, the values match what `browser` reads on the live page, including a discounted item if the client returns prices, and, in a git repository, `git check-ignore` lists the client's `.env`.

## 4. Report

Give the user the client's path, the command that runs it, the endpoints it calls, and how it signs in. Say what stops working when the captured session expires.
