import "katex/dist/katex.min.css";
import "./basalt.css";
import "./doc/document.css?scoped";
import "./styles.css";
import { install } from "./render";

const container = document.getElementById("root");
if (container) install(container);
