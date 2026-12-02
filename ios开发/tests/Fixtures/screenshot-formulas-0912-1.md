好的，以下是用于测试的大量富文本与 LaTeX 公式内容，涵盖行内公式、行间公式、多行对齐、矩阵、分段函数、表格及混合排版等场景。

---

### 1. 行内公式与基本符号

质能方程 $E = mc^2$ 是物理学中最著名的公式之一。欧拉恒等式 $e^{i\pi} + 1 = 0$ 将五个最重要的数学常数联系在一起。对于任意 $\epsilon > 0$，存在 $\delta > 0$，使得当 $|x - x_0| < \delta$ 时，有 $|f(x) - f(x_0)| < \epsilon$。希腊字母表包括 $\alpha, \beta, \gamma, \Gamma, \Delta, \varepsilon, \zeta, \eta, \theta, \vartheta, \iota, \kappa, \lambda, \Lambda, \mu, \nu, \xi, \Xi, \pi, \Pi, \rho, \sigma, \Sigma, \tau, \upsilon, \Upsilon, \phi, \Phi, \chi, \psi, \Psi, \omega, \Omega$。

---

### 2. 行间公式与编号

$$
\int_{-\infty}^{\infty} e^{-x^2} \, dx = \sqrt{\pi} \tag{1}
$$

$$
\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6} \tag{2}
$$

$$
\nabla \times \mathbf{E} = -\frac{\partial \mathbf{B}}{\partial t} \tag{3}
$$

---

### 3. 多行对齐（align）

$$
\begin{aligned}
f(x) &= (x+1)^3 \\
&= x^3 + 3x^2 + 3x + 1 \\
&= x(x^2 + 3x + 3) + 1
\end{aligned} \tag{4}
$$

$$
\begin{aligned}
\frac{d}{dx}\left[ \int_{a(x)}^{b(x)} f(t)\,dt \right] &= f(b(x))\cdot b'(x) - f(a(x))\cdot a'(x) \\
&\quad \text{(Leibniz 积分法则)}
\end{aligned} \tag{5}
$$

---

### 4. 矩阵与行列式

$$
A = \begin{pmatrix}
a_{11} & a_{12} & a_{13} \\
a_{21} & a_{22} & a_{23} \\
a_{31} & a_{32} & a_{33}
\end{pmatrix}, \quad
\det(A) = \begin{vmatrix}
a_{11} & a_{12} & a_{13} \\
a_{21} & a_{22} & a_{23} \\
a_{31} & a_{32} & a_{33}
\end{vmatrix}
$$

$$
B = \left[\begin{array}{ccc|c}
1 & 2 & 3 & 4 \\
5 & 6 & 7 & 8 \\
9 & 10 & 11 & 12
\end{array}\right], \quad
C = \begin{Bmatrix} x \\ y \\ z \end{Bmatrix}
$$

---

### 5. 分段函数与 cases

$$
f(x) = \begin{cases}
x^2 & \text{if } x \geq 0, \\
-x^2 & \text{if } x < 0.
\end{cases} \tag{6}
$$

$$
\operatorname{sgn}(x) = \begin{cases}
1 & x > 0, \\
0 & x = 0, \\
-1 & x < 0.
\end{cases}
$$

---

### 6. 大型运算符与嵌套

$$
\prod_{k=1}^{n} \left(1 + \frac{1}{k}\right) = n+1
$$

$$
\iiint\limits_{V} \nabla \cdot \mathbf{F} \, dV = \oiint\limits_{\partial V} \mathbf{F} \cdot d\mathbf{S}
$$

$$
\lim_{n \to \infty} \left(1 + \frac{1}{n}\right)^n = e, \quad \bigcup_{n=1}^{\infty} A_n = A_1 \cup A_2 \cup A_3 \cup \cdots
$$

---

### 7. 化学方程式与物理量

$$
\ce{2H2 + O2 -> 2H2O}
$$

$$
\Delta G^\circ = -RT \ln K, \quad \hat{H}\psi = E\psi
$$

$$
\vec{F} = q(\vec{E} + \vec{v} \times \vec{B}), \quad \langle \psi | \hat{A} | \psi \rangle = \int \psi^*(\mathbf{r}) \hat{A} \psi(\mathbf{r}) \, d^3\mathbf{r}
$$

---

### 8. 表格（Markdown + LaTeX 混合）

| 函数 | 导数 | 积分 |
| :--- | :--- | :--- |
| $\sin x$ | $\cos x$ | $-\cos x + C$ |
| $\cos x$ | $-\sin x$ | $\sin x + C$ |
| $e^x$ | $e^x$ | $e^x + C$ |
| $\ln x$ | $\frac{1}{x}$ | $x\ln x - x + C$ |
| $\tan x$ | $\sec^2 x$ | $-\ln|\cos x| + C$ |

---

### 9. 复杂嵌套与装饰

$$
\underbrace{\overbrace{a + b + c}^{\text{三项之和}} + d}_{\text{四项总计}} = S
$$

$$
\boxed{E = \hbar \omega, \quad p = \hbar k}
$$

$$
\cancel{x - x} + \bcancel{y - y} + \xcancel{z - z} = 0
$$

$$
\stackrel{\text{def}}{=} \quad \overset{k}{\longrightarrow} \quad \underset{n \to \infty}{\lim}
$$

---

### 10. 长公式换行与注释

$$
\begin{split}
I &= \int_0^1 \int_0^1 \frac{1}{1 - xy} \, dx \, dy \\
&= \sum_{n=0}^{\infty} \int_0^1 \int_0^1 (xy)^n \, dx \, dy \\
&= \sum_{n=0}^{\infty} \left(\int_0^1 x^n \, dx\right)\left(\int_0^1 y^n \, dy\right) \\
&= \sum_{n=0}^{\infty} \frac{1}{(n+1)^2} = \frac{\pi^2}{6}
\end{split} \tag{7}
$$

---

以上内容覆盖了行内/行间、编号/无编号、对齐、矩阵、分段、大型运算符、化学式、表格、装饰符号及长公式拆分等典型 LaTeX 渲染场景，可用于全面测试富文本与公式渲染效果。如需补充特定类型（如交换图、tikz、代码块高亮等），请告知。