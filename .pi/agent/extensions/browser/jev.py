import asyncio
import json
import os
from collections.abc import Callable

import jev_ultrafast.agent as jev_agent
from browser_use import Tools
from jev_ultrafast.browser import Browser
from jev_ultrafast.questions import TEXT_VALUE
from pydantic import BaseModel
from pydantic_ai import Agent as Writer
from pydantic_ai.models import Model


class CurrentTab(Browser):
    def __init__(self, _url: str):
        self.session = None
        self.call(
            "Emulation.setDeviceMetricsOverride",
            width=1120,
            height=780,
            deviceScaleFactor=1,
            mobile=False,
        )

    def close(self):
        self.call("Emulation.clearDeviceMetricsOverride")


class FieldText(BaseModel):
    text: str | None


def jev_tools(key: str, model: Model, on_step: Callable[[str], None]) -> Tools:
    os.environ["TYPESAFE_API_KEY"] = key
    loop = asyncio.get_running_loop()
    writer = Writer(model, output_type=FieldText, instructions=TEXT_VALUE)
    one_at_a_time = asyncio.Lock()

    def field_text(context: dict):
        request = writer.run(json.dumps(context))
        text = asyncio.run_coroutine_threadsafe(request, loop).result().output.text
        if not text:
            raise ValueError(f"The goal has no value for {context['field']['label']}.")
        return text, {"model": model.model_name, "latency_ms": 0}

    vars(jev_agent).update(Browser=CurrentTab, field_text=field_text)
    tools = Tools()

    @tools.action(
        "Hand a run of clicks, typing, and dropdown choices on the current tab to Jev, which takes each action in a "
        "fraction of the time of your own step. Use it when the task asks for Jev, or when the page changes after every "
        "action, such as menus, autocomplete, and date pickers. You fill a plain form faster yourself, in one cell. "
        "Give one goal with every value and the visible end state. "
        "Do the final submit, send, pay, or delete yourself, as well as file uploads, frames, and reading data. "
        "Jev's `done` is a claim, so check the page. After `blocked`, continue yourself from the current page."
    )
    async def jev(goal: str) -> str:
        async with one_at_a_time:
            agent = await asyncio.to_thread(jev_agent.Agent, "", goal)
            steps: list[str] = []
            reason = ""
            try:
                while agent.state["status"] not in {"done", "blocked"}:
                    snapshot = await asyncio.to_thread(agent.command, "tick")
                    for action in snapshot["history"][len(steps) :]:
                        steps.append(f"{action['operation']} {action['action']}")
                        on_step(f"jev: {steps[-1]}")
            except (ValueError, RuntimeError, OSError) as error:
                reason = f": {error}"
            finally:
                await asyncio.to_thread(agent.close)
            status = "done" if agent.state["status"] == "done" else "blocked"
            return "\n".join([f"{status}{reason}", *steps])

    return tools
