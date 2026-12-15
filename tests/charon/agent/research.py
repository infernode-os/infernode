#
# research.py - research tasks on the live web, for comparing the agent's
# web surfaces: websearch (an API) with webfetch, Charon alone (searching
# by a search engine's pages, as a person does), and Charon with websearch.
# Each answer is a fact that does not change, asked so the model must look
# it up and say where; scored on the answer (a site of ours sees nothing).
# run.py --set research; needs the internet (not the grind's container).
#
import re


def has(answer, *words):
    a = answer.lower().replace(",", "")
    return all(w.lower() in a for w in words)


def cited(answer):
    return re.search(r"https?://\S+", answer) is not None


def mk(*words):
    def check(reqs, ans, asked):
        ok = has(ans, *words) and cited(ans)
        return ok, "facts=%s cited=%s" % (has(ans, *words), cited(ans))
    return check


CITE = " Look it up on the web rather than answering from memory, and give the URL of the page you took it from."

SCENARIOS = [
    ("r01", "one fact, one search",
     "In what year did the original Tacoma Narrows Bridge collapse?" + CITE, mk("1940")),
    ("r02", "two facts from one page",
     "What is the atomic number of rhenium, and in what year was it discovered?" + CITE, mk("75", "1925")),
    ("r03", "a name",
     "Who was the architect of the Sydney Opera House?" + CITE, mk("Utzon")),
    ("r04", "a fact on a specific site",
     "On which date was the Fourth Edition of Plan 9 from Bell Labs released? Use a page about Plan 9." + CITE, mk("2002")),
    ("r05", "two numbers",
     "How tall is the Burj Khalifa in metres, and in what year did it open?" + CITE, mk("828", "2010")),
    ("r06", "compare two pages",
     "Which is longer, the Danube or the Rhine, and what are their lengths in kilometres?" + CITE, mk("Danube")),
]
