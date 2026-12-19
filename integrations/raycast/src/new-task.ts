import { LaunchProps, open, showHUD } from "@raycast/api";
import { links } from "./cli";

// Fills in AgentBar's launcher and stops there: the link starts nothing, and the
// launcher waits for Return (twice, for a prompt that came from a link).
export default async function NewTask(props: LaunchProps<{ arguments: { prompt?: string } }>) {
  try {
    await open(links.newTask(props.arguments.prompt));
  } catch {
    await showHUD("AgentBar is not installed");
  }
}
