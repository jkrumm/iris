import "katex/dist/katex.min.css";
import "./doc/document.css?scoped";
import "basalt-ui/tokens.css";
import "./styles.css";
import { install } from "./render";

const container = document.getElementById("root");
if (container) install(container);
