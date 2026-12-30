import { createRoot } from "react-dom/client";
import App from "./App.jsx";
import "./styles.css";

// 그리기 전에 지난번에 고른 화면(밝은/어두운)을 맞춘다
try { if (localStorage.getItem("drwatch-theme") === "dark") document.documentElement.dataset.theme = "dark"; } catch (e) { /* 밝은 화면으로 둔다 */ }

createRoot(document.getElementById("root")).render(<App />);
