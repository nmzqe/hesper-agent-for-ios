# 📚 跨学科公式与知识富文本大全

> 编制说明：本资料按 **数学 → 物理 → 化学 → 附录** 四大板块展开，覆盖本科核心课程。所有公式均采用 LaTeX 排版，重要结论配 **⚠️ 易错点** 与 **💡 记忆口诀**。

---

# 第一部分：高等数学（微积分）

## 1.1 极限与连续

$$\lim_{x\to x_0}f(x)=A \iff \lim_{x\to x_0^+}f(x)=\lim_{x\to x_0^-}f(x)=A$$

**两个重要极限**

$$\lim_{x\to 0}\frac{\sin x}{x}=1,\qquad \lim_{x\to\infty}\left(1+\frac1x\right)^x=e$$

**等价无穷小**（$x\to0$）：

| 表达式 | 等价 | 表达式 | 等价 |
|:---|:---:|:---|:---:|
| $\sin x$ | $\sim x$ | $\tan x$ | $\sim x$ |
| $\arcsin x$ | $\sim x$ | $\arctan x$ | $\sim x$ |
| $1-\cos x$ | $\sim \dfrac{x^2}{2}$ | $e^x-1$ | $\sim x$ |
| $\ln(1+x)$ | $\sim x$ | $(1+x)^\alpha-1$ | $\sim \alpha x$ |
| $a^x-1$ | $\sim x\ln a$ | $x-\ln(1+x)$ | $\sim \dfrac{x^2}{2}$ |

> ⚠️ **易错点**：等价无穷小替换只能用于**乘除因子**，加减中替换需谨慎（除非保留到足够高阶）。

**洛必达法则适用型**：$\dfrac00,\ \dfrac\infty\infty,\ 0\cdot\infty,\ \infty-\infty,\ 1^\infty,\ 0^0,\ \infty^0$

$$1^\infty\ \text{型速算}:\quad \lim u^v = e^{\lim v(u-1)}$$

---

## 1.2 导数与微分

**基本导数表**

| $f(x)$ | $f'(x)$ | $f(x)$ | $f'(x)$ |
|:---|:---:|:---|:---:|
| $C$ | $0$ | $x^\mu$ | $\mu x^{\mu-1}$ |
| $a^x$ | $a^x\ln a$ | $e^x$ | $e^x$ |
| $\log_a x$ | $\dfrac{1}{x\ln a}$ | $\ln x$ | $\dfrac1x$ |
| $\sin x$ | $\cos x$ | $\cos x$ | $-\sin x$ |
| $\tan x$ | $\sec^2x$ | $\cot x$ | $-\csc^2x$ |
| $\sec x$ | $\sec x\tan x$ | $\csc x$ | $-\csc x\cot x$ |
| $\arcsin x$ | $\dfrac{1}{\sqrt{1-x^2}}$ | $\arccos x$ | $-\dfrac{1}{\sqrt{1-x^2}}$ |
| $\arctan x$ | $\dfrac{1}{1+x^2}$ | $\text{arccot}\,x$ | $-\dfrac{1}{1+x^2}$ |

**四则与复合**

$$\left(\frac{u}{v}\right)'=\frac{u'v-uv'}{v^2}\ (v\neq0),\qquad \frac{dy}{dx}=\frac{dy}{du}\cdot\frac{du}{dx}$$

**反函数与参数方程**

$$\frac{dx}{dy}=\frac{1}{\ y'\ },\qquad \frac{dy}{dx}=\frac{\dot y}{\dot x},\qquad \frac{d^2y}{dx^2}=\frac{\ddot y\dot x-\dot y\ddot x}{\dot x^3}$$

**隐函数求导**：对 $F(x,y)=0$ 有 $\displaystyle \frac{dy}{dx}=-\frac{F_x}{F_y}$

**高阶莱布尼茨公式**

$$(uv)^{(n)}=\sum_{k=0}^{n}\binom{n}{k}u^{(n-k)}v^{(k)}$$

---

## 1.3 微分中值定理

| 定理 | 条件 | 结论 |
|:---|:---|:---|
| **罗尔** | $[a,b]$ 连续、$(a,b)$ 可导、$f(a)=f(b)$ | $\exists\xi,\ f'(\xi)=0$ |
| **拉格朗日** | $[a,b]$ 连续、$(a,b)$ 可导 | $f(b)-f(a)=f'(\xi)(b-a)$ |
| **柯西** | 同上，$g'(x)\neq0$ | $\dfrac{f(b)-f(a)}{g(b)-g(a)}=\dfrac{f'(\xi)}{g'(\xi)}$ |

**泰勒公式（拉格朗日余项）**

$$f(x)=\sum_{k=0}^{n}\frac{f^{(k)}(x_0)}{k!}(x-x_0)^k+\frac{f^{(n+1)}(\xi)}{(n+1)!}(x-x_0)^{n+1}$$

**麦克劳林常用展开**

$$e^x=\sum_{n=0}^\infty\frac{x^n}{n!},\quad \sin x=\sum_{n=0}^\infty\frac{(-1)^nx^{2n+1}}{(2n+1)!},\quad \cos x=\sum_{n=0}^\infty\frac{(-1)^nx^{2n}}{(2n)!}$$

$$\ln(1+x)=\sum_{n=1}^\infty\frac{(-1)^{n-1}x^n}{n}\ (-1<x\le1],\quad \frac{1}{1-x}=\sum_{n=0}^\infty x^n\ (|x|<1)$$

$$(1+x)^\alpha=1+\alpha x+\frac{\alpha(\alpha-1)}{2!}x^2+\cdots\ (|x|<1)$$

---

## 1.4 不定积分核心表

$$\int x^\mu dx=\frac{x^{\mu+1}}{\mu+1}+C\ (\mu\neq-1),\qquad \int\frac{dx}{x}=\ln|x|+C$$

$$\int e^x dx=e^x+C,\qquad \int a^x dx=\frac{a^x}{\ln a}+C$$

$$\int\sin x\,dx=-\cos x+C,\qquad \int\cos x\,dx=\sin x+C$$

$$\int\sec^2x\,dx=\tan x+C,\qquad \int\csc^2x\,dx=-\cot x+C$$

$$\int\tan x\,dx=-\ln|\cos x|+C,\qquad \int\cot x\,dx=\ln|\sin x|+C$$

$$\int\sec x\,dx=\ln|\sec x+\tan x|+C,\qquad \int\csc x\,dx=\ln|\csc x-\cot x|+C$$

$$\int\frac{dx}{1+x^2}=\arctan x+C,\qquad \int\frac{dx}{\sqrt{1-x^2}}=\arcsin x+C$$

$$\int\frac{dx}{a^2+x^2}=\frac1a\arctan\frac xa+C,\qquad \int\frac{dx}{\sqrt{a^2-x^2}}=\arcsin\frac xa+C$$

$$\int\frac{dx}{x^2-a^2}=\frac{1}{2a}\ln\left|\frac{x-a}{x+a}\right|+C$$

$$\int\frac{dx}{\sqrt{x^2\pm a^2}}=\ln\left|x+\sqrt{x^2\pm a^2}\right|+C$$

$$\int\sqrt{a^2-x^2}\,dx=\frac{a^2}{2}\arcsin\frac xa+\frac x2\sqrt{a^2-x^2}+C$$

**分部积分**：$\displaystyle\int u\,dv=uv-\int v\,du$

> 💡 **口诀（选 $u$ 优先序）**：「反、对、幂、指、三」——排在前面的优先设为 $u$。

**三角换元**：$\sqrt{a^2-x^2}\to x=a\sin t$；$\sqrt{a^2+x^2}\to x=a\tan t$；$\sqrt{x^2-a^2}\to x=a\sec t$

---

## 1.5 定积分与几何应用

**牛顿—莱布尼茨**：$\displaystyle\int_a^b f(x)dx=F(b)-F(a)$

**变限积分求导**

$$\frac{d}{dx}\int_{\varphi(x)}^{\psi(x)}f(t)\,dt=f[\psi(x)]\psi'(x)-f[\varphi(x)]\varphi'(x)$$

**常用结论**

$$\int_0^{\pi/2}\sin^nx\,dx=\int_0^{\pi/2}\cos^nx\,dx=\begin{cases}\dfrac{(n-1)!!}{n!!}\cdot\dfrac\pi2,& n\ \text{偶}\\[2mm]\dfrac{(n-1)!!}{n!!},& n\ \text{奇}\end{cases}$$

$$\int_0^\infty e^{-x^2}dx=\frac{\sqrt\pi}{2},\qquad \int_0^\infty x^ne^{-x}dx=n!,\qquad \int_{-\infty}^{+\infty}\frac{\sin x}{x}dx=\pi$$

**几何量**

| 量 | 公式 |
|:---|:---|
| 平面面积（直角） | $S=\displaystyle\int_a^b\left[f(x)-g(x)\right]dx$ |
| 极坐标面积 | $S=\dfrac12\displaystyle\int_\alpha^\beta \rho^2(\theta)d\theta$ |
| 弧长 | $s=\displaystyle\int_a^b\sqrt{1+y'^2}dx=\int_\alpha^\beta\sqrt{\dot x^2+\dot y^2}\,dt$ |
| 旋转体体积（绕 $x$ 轴） | $V=\pi\displaystyle\int_a^b y^2dx$ |
| 旋转侧面积 | $S=2\pi\displaystyle\int_a^b y\sqrt{1+y'^2}\,dx$ |
| 形心 | $\bar x=\dfrac{\int x\,dA}{\int dA}$ |

---

## 1.6 多元微积分与场论

**全微分**：$dz=\dfrac{\partial z}{\partial x}dx+\dfrac{\partial z}{\partial y}dy$

**复合/隐函数**：$\dfrac{\partial z}{\partial x}=\dfrac{\partial z}{\partial u}\dfrac{\partial u}{\partial x}+\dfrac{\partial z}{\partial v}\dfrac{\partial v}{\partial x}$，$\quad\dfrac{\partial y}{\partial x}=-\dfrac{F_x}{F_y}$

**二元泰勒**（$h=\Delta x,k=\Delta y$）：

$$f(x_0+h,y_0+k)=\sum_{n=0}^{\infty}\frac{1}{n!}\left(h\frac{\partial}{\partial x}+k\frac{\partial}{\partial y}\right)^nf(x_0,y_0)$$

**极值判别**：记 $A=f_{xx},B=f_{xy},C=f_{yy}$

$$\Delta=AC-B^2\ \begin{cases}>0,\ A>0\Rightarrow\text{极小值}\\[1mm]>0,\ A<0\Rightarrow\text{极大值}\\[1mm]<0\Rightarrow\text{非极值（鞍点）}\end{cases}$$

**拉格朗日乘数法**：$\nabla f=\lambda\nabla g$

**重积分**

$$\iint_\Sigma f\,dS=\iint_D f\left(x,y,\sqrt{R^2-x^2-y^2}\right)\frac{R}{\sqrt{R^2-x^2-y^2}}dxdy$$

$$\iiint_\Omega f\,dv=\int\!\!\int\!\!\int f(\rho,\theta,z)\,\rho\,d\rho d\theta dz\ \ (\text{柱})\quad\quad \iiint f\,r^2\sin\varphi\,dr d\varphi d\theta\ \ (\text{球})$$

**场论三算子**

$$\text{grad}\,u=\nabla u=\left(u_x,u_y,u_z\right),\qquad \text{div}\,\vec A=\nabla\cdot\vec A=\frac{\partial P}{\partial x}+\frac{\partial Q}{\partial y}+\frac{\partial R}{\partial z}$$

$$\text{rot}\,\vec A=\nabla\times\vec A=\begin{vmatrix}\vec i&\vec j&\vec k\\[1mm]\dfrac{\partial}{\partial x}&\dfrac{\partial}{\partial y}&\dfrac{\partial}{\partial z}\\[2mm]P&Q&R\end{vmatrix}$$

**三大积分定理**

$$\oint_L P\,dx+Q\,dy=\iint_D\left(\frac{\partial Q}{\partial x}-\frac{\partial P}{\partial y}\right)dxdy\quad(\textbf{格林})$$

$$\oiint_\Sigma P\,dydz+Q\,dzdx+R\,dxdy=\iiint_\Omega\left(\frac{\partial P}{\partial x}+\frac{\partial Q}{\partial y}+\frac{\partial R}{\partial z}\right)dv\quad(\textbf{高斯})$$

$$\oint_\Gamma P\,dx+Q\,dy+R\,dz=\iint_\Sigma\begin{vmatrix}\cos\alpha&\cos\beta&\cos\gamma\\[1mm]\partial_x&\partial_y&\partial_z\\[1mm]P&Q&R\end{vmatrix}dS\quad(\textbf{斯托克斯})$$

---

## 1.7 级数敛散判别

| 判别法 | 判据 |
|:---|:---|
| 比较 | $0\le u_n\le v_n$，$\sum v_n$ 收敛 $\Rightarrow\sum u_n$ 收敛 |
| 比值（达朗贝尔） | $\lim\dfrac{u_{n+1}}{u_n}=\rho<1$ 收敛，$>1$ 发散 |
| 根值（柯西） | $\lim\sqrt[n]{u_n}=\rho<1$ 收敛 |
| 积分 | $\sum f(n)$ 与 $\int_1^\infty f(x)dx$ 同敛散 |
| 莱布尼茨（交错） | $u_n$ 单调递减趋于 $0$ ⇒ 收敛，且 $|S|\le u_1$ |

$$p\ \text{级数}:\ \sum\frac1{n^p}\ \begin{cases}p>1&\text{收敛}\\p\le1&\text{发散}\end{cases}\qquad\text{调和级数}\ \sum\frac1n=\infty$$

**幂级数收敛半径**：$R=\lim\left|\dfrac{a_n}{a_{n+1}}\right|=\dfrac{1}{\lim\sqrt[n]{|a_n|}}$

---

## 1.8 常微分方程

| 类型 | 形式 | 解法/通解 |
|:---|:---|:---|
| 可分离 | $\dfrac{dy}{dx}=f(x)g(y)$ | $\displaystyle\int\frac{dy}{g(y)}=\int f(x)dx$ |
| 齐次 | $y'=\varphi\!\left(\frac yx\right)$ | 令 $u=\frac yx$ |
| 一阶线性 | $y'+P(x)y=Q(x)$ | $y=e^{-\int P dx}\left(\int Qe^{\int P dx}dx+C\right)$ |
| 伯努利 | $y'+Py=Qy^n$ | 令 $z=y^{1-n}$ |
| 可降阶 | $y''=f(x,y')$ | 令 $p=y'$ |
| 二阶常系数齐次 | $y''+py'+qy=0$ | 
