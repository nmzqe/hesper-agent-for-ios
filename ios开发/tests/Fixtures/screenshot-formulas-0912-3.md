好的，再来一组不同风格的测试内容，补充上一轮未覆盖的场景：

---

### 1. 带颜色的公式（color / textcolor）

$$
\textcolor{red}{E = mc^2}, \quad \color{blue} \nabla \cdot \mathbf{B} = 0, \quad \textcolor{green!60!black}{\int_a^b f(x)\,dx}
$$

---

### 2. 字体切换

$$
\mathrm{d}s^2 = -c^2 \mathrm{d}t^2 + \mathrm{d}x^2 + \mathrm{d}y^2 + \mathrm{d}z^2
$$

$$
\mathcal{L} = T - V, \quad \mathscr{H} = \sum p_i \dot{q}_i - \mathcal{L}, \quad \mathbb{R}^n, \quad \mathfrak{g}, \quad \mathsf{P} \neq \mathsf{NP}
$$

$$
\text{Normal text vs } \mathtt{monospace} \text{ vs } \boldsymbol{\text{bold symbol } \alpha}
$$

---

### 3. 箭头与关系符号大全

$$
A \Rightarrow B, \quad C \Leftarrow D, \quad E \Leftrightarrow F
$$

$$
X \mapsto Y, \quad A \hookrightarrow B, \quad C \twoheadrightarrow D, \quad E \xrightarrow{\;f\;} F \xleftarrow{\;g\;} G
$$

$$
a \equiv b, \quad c \cong d, \quad e \sim f, \quad g \approx h, \quad i \propto j, \quad k \ll l, \quad m \gg n
$$

---

### 4. 括号自适应大小

$$
\left( \frac{\partial^2 u}{\partial t^2} \right) = c^2 \left[ \frac{\partial^2 u}{\partial x^2} + \frac{\partial^2 u}{\partial y^2} \right]
$$

$$
\Bigg\langle \psi \Bigg| \hat{O} \Bigg| \phi \Bigg\rangle = \biggl( \int \psi^* \hat{O} \phi \, d\tau \biggr)
$$

---

### 5. 数组与多列排版（array）

$$
\begin{array}{rcl}
\text{Maxwell 方程组} & : & \nabla \cdot \mathbf{E} = \dfrac{\rho}{\varepsilon_0} \\[6pt]
& & \nabla \cdot \mathbf{B} = 0 \\[6pt]
& & \nabla \times \mathbf{E} = -\dfrac{\partial \mathbf{B}}{\partial t} \\[6pt]
& & \nabla \times \mathbf{B} = \mu_0 \mathbf{J} + \mu_0 \varepsilon_0 \dfrac{\partial \mathbf{E}}{\partial t}
\end{array}
$$

---

### 6. 上下标极限位置

$$
\sum\nolimits_{i=1}^{N} a_i \quad \text{vs} \quad \sum_{i=1}^{N} a_i
$$

$$
\int\limits_0^\infty e^{-x}\,dx \quad \text{vs} \quad \int_0^\infty e^{-x}\,dx
$$

---

### 7. 连分数与根号嵌套

$$
a_0 + \cfrac{1}{a_1 + \cfrac{1}{a_2 + \cfrac{1}{a_3 + \ddots}}}
$$

$$
\sqrt{2 + \sqrt{2 + \sqrt{2 + \sqrt{2 + \cdots}}}} = 2
$$

---

### 8. 交换图风格（纯 LaTeX 模拟）

$$
\begin{array}{ccccc}
A & \xrightarrow{\;f\;} & B & \xrightarrow{\;g\;} & C \\
\downarrow{\alpha} & & \downarrow{\beta} & & \downarrow{\gamma} \\
A' & \xrightarrow{\;f'\;} & B' & \xrightarrow{\;g'\;} & C'
\end{array}
$$

---

### 9. 代码块 + 公式混排

```python
# 数值验证 Basel 问题
import numpy as np
s = sum(1/n**2 for n in range(1, 10**7))
print(f"∑1/n² ≈ {s:.10f}, π²/6 ≈ {np.pi**2/6:.10f}")
```

对应理论值：

$$
\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6} \approx 1.6449340668
$$

---

### 10. 引用、脚注与列表混合

> **定理 (Cauchy-Schwarz)**：对任意内积空间中的向量 $u, v$，有
> $$|\langle u, v \rangle|^2 \leq \langle u, u \rangle \cdot \langle v, v \rangle$$
> 等号成立当且仅当 $u$ 与 $v$ 线性相关。

- 无序列表项含公式：$\displaystyle \lim_{x \to 0} \frac{\sin x}{x} = 1$
- 另一项：$\displaystyle \Gamma(n) = (n-1)!$
    - 嵌套子项：$\displaystyle B(p,q) = \frac{\Gamma(p)\Gamma(q)}{\Gamma(p+q)}$

1. 有序列表第一项：$\oint_C \mathbf{F} \cdot d\mathbf{r} = \iint_S (\nabla \times \mathbf{F}) \cdot d\mathbf{S}$
2. 有序列表第二项：$\displaystyle \hat{f}(\xi) = \int_{-\infty}^{\infty} f(x) e^{-2\pi i x \xi}\,dx$

---

本轮新增了颜色、字体族、箭头全集、括号缩放、array 排版、连分数、交换图模拟、代码块混排以及引用/列表嵌套公式等场景。如果渲染正常，说明富文本与 LaTeX 引擎工作良好；若某类公式显示异常，可告诉我具体哪一节，我来针对性调整或排查。