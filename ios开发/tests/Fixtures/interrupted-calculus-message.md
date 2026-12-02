## 常见导数表与高等数学必背积分表

下面按“**优先背诵 → 常用技巧 → 常见极限**”整理。默认函数在有意义且可导的范围内成立，积分中的 \(C\) 为任意常数。

---

# 一、基本导数公式

## 1. 常数、幂函数、指数与对数

| 函数 \(y\) | 导数 \(y'\) |
|---|---|
| \(C\) | \(0\) |
| \(x\) | \(1\) |
| \(x^n\) | \(nx^{n-1}\) |
| \(\sqrt{x}=x^{1/2}\) | \(\dfrac{1}{2\sqrt{x}}\) |
| \(\dfrac1x=x^{-1}\) | \(-\dfrac1{x^2}\) |
| \(e^x\) | \(e^x\) |
| \(a^x\) | \(a^x\ln a\quad(a>0,\ a\ne1)\) |
| \(\ln x\) | \(\dfrac1x\) |
| \(\log_a x\) | \(\dfrac1{x\ln a}\) |
| \(\ln|x|\) | \(\dfrac1x\quad(x\ne0)\) |

### 最重要的复合函数形式

若 \(u=u(x)\)，则：

\[
(u^n)'=nu^{n-1}u'
\]

\[
(e^u)'=e^u u'
\]

\[
(a^u)'=a^u\ln a\cdot u'
\]

\[
(\ln|u|)'=\frac{u'}u
\]

---

## 2. 三角函数导数

| 函数 \(y\) | 导数 \(y'\) |
|---|---|
| \(\sin x\) | \(\cos x\) |
| \(\cos x\) | \(-\sin x\) |
| \(\tan x\) | \(\sec^2x=\dfrac1{\cos^2x}\) |
| \(\cot x\) | \(-\csc^2x=-\dfrac1{\sin^2x}\) |
| \(\sec x\) | \(\sec x\tan x\) |
| \(\csc x\) | \(-\csc x\cot x\) |

复合函数：

\[
(\sin u)'=\cos u\cdot u'
\]

\[
(\cos u)'=-\sin u\cdot u'
\]

\[
(\tan u)'=\sec^2u\cdot u'
\]

\[
(\cot u)'=-\csc^2u\cdot u'
\]

---

## 3. 反三角函数导数

| 函数 \(y\) | 导数 \(y'\) |
|---|---|
| \(\arcsin x\) | \(\dfrac1{\sqrt{1-x^2}}\) |
| \(\arccos x\) | \(-\dfrac1{\sqrt{1-x^2}}\) |
| \(\arctan x\) | \(\dfrac1{1+x^2}\) |
| \(\operatorname{arccot}x\) | \(-\dfrac1{1+x^2}\) |

复合形式：

\[
(\arcsin u)'=\frac{u'}{\sqrt{1-u^2}}
\]

\[
(\arccos u)'=-\frac{u'}{\sqrt{1-u^2}}
\]

\[
(\arctan u)'=\frac{u'}{1+u^2}
\]

---

# 二、求导法则

## 1. 和、差、常数倍

\[
(f\pm g)'=f'\pm g'
\]

\[
(Cf)'=Cf'
\]

## 2. 乘法法则

\[
(fg)'=f'g+fg'
\]

记忆：**前导后不导，加上前不导后导**。

## 3. 商法则

\[
\left(\frac fg\right)'
=\frac{f'g-fg'}{g^2}
\]

记忆：**上导下不导，减去上不导下导，除以下平方**。

## 4. 复合函数求导——链式法则

\[
[f(g(x))]'=f'(g(x))g'(x)
\]

例如：

\[
(\sin x^2)'=2x\cos x^2
\]

\[
\left(\ln(1+x^2)\right)'
=\frac{2x}{1+x^2}
\]

---

# 三、高阶导数与参数方程

## 1. 常见二阶导数

\[
(x^n)''=n(n-1)x^{n-2}
\]

\[
(e^x)^{(n)}=e^x
\]

\[
(\sin x)''=-\sin x
\]

\[
(\cos x)''=-\cos x
\]

三角函数高阶导数按四次循环：

\[
\sin x\to\cos x\to-\sin x\to-\cos x\to\sin x
\]

## 2. 参数方程

若

\[
x=x(t),\qquad y=y(t),
\]

则

\[
\frac{dy}{dx}=\frac{dy/dt}{dx/dt}
\]

二阶导数：

\[
\frac{d^2y}{dx^2}
=
\frac{\dfrac d{dt}\left(\dfrac{dy}{dx}\right)}
{\dfrac{dx}{dt}}
\]

---

# 四、常见不定积分表

## 1. 基本积分

| 被积函数 | 原函数 |
|---|---|
| \(x^n\) | \(\dfrac{x^{n+1}}{n+1}+C,\quad n\ne-1\) |
| \(\dfrac1x\) | \(\ln|x|+C\) |
| \(e^x\) | \(e^x+C\) |
| \(a^x\) | \(\dfrac{a^x}{\ln a}+C\) |
| \(\sin x\) | \(-\cos x+C\) |
| \(\cos x\) | \(\sin x+C\) |
| \(\sec^2x\) | \(\tan x+C\) |
| \(\csc^2x\) | \(-\cot x+C\) |
| \(\sec x\tan x\) | \(\sec x+C\) |
| \(\csc x\cot x\) | \(-\csc x+C\) |

特别注意：

\[
\int\frac{dx}{x}=\ln|x|+C
\]

不是 \(\ln x+C\)。

---

## 2. 含复合函数的基本积分

若 \(u=u(x)\)，则：

\[
\int u^n u'\,dx=\frac{u^{n+1}}{n+1}+C
\quad(n\ne-1)
\]

\[
\int \frac{u'}u\,dx=\ln|u|+C
\]

\[
\int e^u u'\,dx=e^u+C
\]

\[
\int a^u u'\,dx=\frac{a^u}{\ln a}+C
\]

\[
\int \cos u\cdot u'\,dx=\sin u+C
\]

\[
\int \sin u\cdot u'\,dx=-\cos u+C
\]

\[
\int \frac{u'}{1+u^2}\,dx=\arctan u+C
\]

\[
\int \frac{u'}{\sqrt{1-u^2}}\,dx=\arcsin u+C
\]

---

## 3. 三角函数积分

\[
\int\tan x\,dx=-\ln|\cos x|+C
\]

也可写为：

\[
\int\tan x\,dx=\ln|\sec x|+C
\]

\[
\int\cot x\,dx=\ln|\sin x|+C
\]

\[
\int\sec x\,dx
=\ln|\sec x+\tan x|+C
\]

\[
\int\csc x\,dx
=\ln|\csc x-\cot x|+C
\]

---

## 4. 常见特殊形式

设 \(a>0\)：

\[
\int\frac{dx}{a^2+x^2}
=
\frac1a\arctan\frac xa+C
\]

\[
\int\frac{dx}{\sqrt{a^2-x^2}}
=
\arcsin\frac xa+C
\]

\[
\int\frac{dx}{a^2-x^2}
=
\frac1{2a}
\ln\left|\frac{a+x}{a-x}\right|+C
\]

\[
\int\frac{dx}{x^2-a^2}
=
\frac1{2a}
\ln\left|\frac{x-a}{x+a}\right|+C
\]

\[
\int\frac{dx}{\sqrt{x^2+a^2}}
=
\ln\left|x+\sqrt{x^2+a^2}\right|+C
\]

\[
\int\frac{dx}{\sqrt{x^2-a^2}}
=
\ln\left|x+\sqrt{x^2-a^2}\right|+C
\]

---

# 五、积分法则

## 1. 线性性质

\[
\int [af(x)+bg(x)]\,dx
=
a\int f(x)\,dx+b\int g(x)\,dx
\]

## 2. 换元积分法

若令

\[
u=g(x),\qquad du=g'(x)\,dx,
\]

则：

\[
\int f(g(x))g'(x)\,dx
=
\int f(u)\,du
\]

例：

\[
\int 2x\cos(x^2)\,dx
\]

令 \(u=x^2\)，则 \(du=2x\,dx\)，所以：

\[
\int 2x\cos(x^2)\,dx=\sin(x^2)+C
\]

## 3. 分部积分法

\[
\boxed{\int u\,dv=uv-\int v\,du}
\]

常用选择顺序：

\[
\text{反三角函数}
\;>\;
\text{对数函数}
\;>\;
\text{幂函数}
\;>\;
\text{三角函数}
\;>\;
\text{指数函数}
\]

常见例子：

\[
\int x e^x\,dx=xe^x-e^x+C
\]

\[
\int x\sin x\,dx=-x\cos x+\sin x+C
\]

---

# 六、定积分与微积分基本定理

## 1. 定积分基本性质

\[
\int_a^b f(x)\,dx
=
-\int_b^a f(x)\,dx
\]

\[
\int_a^a f(x)\,dx=0
\]

\[
\int_a^b f(x)\,dx
=
\int_a^c f(x)\,dx+\int_c^b f(x)\,dx
\]

\[
\int_a^b [\alpha f(x)+\beta g(x)]dx
=
\alpha\int_a^b f(x)dx+
\beta\int_a^b g(x)dx
\]

## 2. 牛顿—莱布尼茨公式

若 \(F'(x)=f(x)\)，则：

\[
\boxed{\int_a^b f(x)\,dx=F(b)-F(a)}
\]

## 3. 变上限积分求导

\[
\frac d{dx}\int_a^x f(t)\,dt=f(x)
\]

若上、下限都是 \(x\) 的函数：

\[
\frac d{dx}\int_{\alpha(x)}^{\beta(x)}f(t)\,dt
=
f(\beta(x))\beta'(x)
-
f(\alpha(x))\alpha'(x)
\]

---

# 七、常用定积分技巧

## 1. 定积分换元

若 \(x=\varphi(t)\)，则：

\[
\int_a^b f(x)\,dx
=
\int_{\alpha}^{\beta}
f(\varphi(t))\varphi'(t)\,dt
\]

其中：

\[
\varphi(\alpha)=a,\qquad \varphi(\beta)=b
\]

## 2. 定积分分部积分

\[
\boxed{
\int_a^b u\,dv
=
[uv]_a^b-\int_a^b v\,du
}
\]

## 3. 奇偶函数

若 \(f(x)\) 是偶函数：

\[
\int_{-a}^a f(x)\,dx
=
2\int_0^a f(x)\,dx
\]

若 \(f(x)\) 是奇函数：

\[
\int_{-a}^a f(x)\,dx=0
\]

---

# 八、高数常用极限公式

这些通常也需要熟记：

\[
\lim_{x\to0}\frac{\sin x}{x}=1
\]

\[
\lim_{x\to0}\frac{\tan x}{x}=1
\]

\[
\lim_{x\to0}\frac{1-\cos x}{x^2}=\frac12
\]

\[
\lim_{x\to0}\frac{\ln(1+x)}x=1
\]

\[
\lim_{x\to0}\frac{e^x-1}{x}=1
\]

\[
\lim_{x\to0}\frac{a^x-1}{x}=\ln a
\]

\[
\lim_{x\to0}\frac{(1+x)^\alpha-1}{x}=\alpha
\]

重要等价无穷小：

\[
\sin x\sim x
\]

\[
\tan x\sim x
\]

\[
\arcsin x\sim x
\]

\[
\arctan x\sim x
\]

\[
\ln(1+x)\sim x
\]

\[
e^x-1\sim x
\]

\[
1-\cos x\sim\frac{x^2}{2}
\]

---

# 九、常用泰勒展开

在 \(x\to0\) 时：

\[
e^x
=
1+x+\frac{x^2}{2!}+\frac{x^3}{3!}+\cdots
\]

\[
\sin x
=
x-\frac{x^3}{3!}+\frac{x^5}{5!}-\cdots
\]

\[
\cos x
=
1-\frac{x^2}{2!}+\frac{x^4}{4!}-\cdots
\]

\[
\ln(1+x)
=
x-\frac{x^2}{2}+\frac{x^3}{3}-\frac{x^4}{4}+\cdots
\]

\[
\frac1{1-x}=1+x+x^2+x^3+\cdots
\quad(|x|<1)
\]

\[
(1+x)^\alpha
=
1+\alpha x+
\frac{\alpha(\alpha-1)}{2!}x^2+\cdots
\]

---

# 十、最优先背诵清单

如果时间有限，先背这几组：

1. \((x^n)'=nx^{n-1}\)
2. \((e^x)'=e^x\)
3. \((\ln|x|)'=1/x\)
4. \((\sin x)'=\cos x\)
5. \((\cos x)'=-\sin x\)
6. \((\tan x)'=\sec^2x\)
7. 乘法、商法则、链式法则
8. \(\displaystyle\int x^n dx=\frac{x^{n+1}}{n+1}+C\)
9. \(\displaystyle\int\frac{dx}{x}=\ln|x|+C\)
10. \(\displaystyle\int e^x dx=e^x+C\)
11. \(\displaystyle\int\sin xdx=-\cos x+C\)
12. \(\displaystyle\int\cos xdx=\sin x+C\)
13. 换元积分法
14. 分部积分法
15. \(\displaystyle\int_a^b f(x)dx=F(b)-F(a)\)
16. \(\displaystyle\lim_{x\to0}\frac{\sin x}{x}=1\)

背公式时建议同时记住：**先认结构，再决定用直接积分、换元还是分部积分**。## 常见导数表和高数必背积分表

下面按“**基础公式 → 求导法则 → 积分公式 → 常用极限**”整理。默认公式在有意义且可导的范围内成立，积分中的 \(C\) 是任意常数。

---

# 一、基本导数公式

## 1. 幂函数、指数函数、对数函数

| 函数 \(y\) | 导数 \(y'\) |
|---|---|
| \(C\) | \(0\) |
| \(x\) | \(1\) |
| \(x^n\) | \(nx^{n-1}\) |
| \(\sqrt{x}=x^{1/2}\) | \(\dfrac{1}{2\sqrt{x}}\) |
| \(\dfrac1x=x^{-1}\) | \(-\dfrac1{x^2}\) |
| \(e^x\) | \(e^x\) |
| \(a^x\) | \(a^x\ln a\) |
| \(\ln x\) | \(\dfrac1x\) |
| \(\ln|x|\) | \(\dfrac1x\) |
| \(\log_a x\) | \(\dfrac1{x\ln a}\) |

其中 \(a>0,\ a\ne1\)。

若 \(u=u(x)\)，则：

\[
(u^n)'=nu^{n-1}u'
\]

\[
(e^u)'=e^u u'
\]

\[
(a^u)'=a^u\ln a\cdot u'
\]

\[
(\ln|u|)'=\frac{u'}u
\]

---

## 2. 三角函数导数

| 函数 \(y\) | 导数 \(y'\) |
|---|---|
| \(\sin x\) | \(\cos x\) |
| \(\cos x\) | \(-\sin x\) |
| \(\tan x\) | \(\sec^2x=\dfrac1{\cos^2x}\) |
| \(\cot x\) | \(-\csc^2x=-\dfrac1{\sin^2x}\) |
| \(\sec x\) | \(\sec x\tan x\) |
| \(\csc x\) | \(-\csc x\cot x\) |

复合函数形式：

\[
(\sin u)'=\cos u\cdot u'
\]

\[
(\cos u)'=-\sin u\cdot u'
\]

\[
(\tan u)'=\sec^2u\cdot u'
\]

\[
(\cot u)'=-\csc^2u\cdot u'
\]

---

## 3. 反三角函数导数

| 函数 \(y\) | 导数 \(y'\) |
|---|---|
| \(\arcsin x\) | \(\dfrac1{\sqrt{1-x^2}}\) |
| \(\arccos x\) | \(-\dfrac1{\sqrt{1-x^2}}\) |
| \(\arctan x\) | \(\dfrac1{1+x^2}\) |
| \(\operatorname{arccot}x\) | \(-\dfrac1{1+x^2}\) |

复合形式：

\[
(\arcsin u)'=\frac{u'}{\sqrt{1-u^2}}
\]

\[
(\arccos u)'=-\frac{u'}{\sqrt{1-u^2}}
\]

\[
(\arctan u)'=\frac{u'}{1+u^2}
\]

---

# 二、求导法则

## 1. 和、差、常数倍

\[
(f\pm g)'=f'\pm g'
\]

\[
(Cf)'=Cf'
\]

## 2. 乘法法则

\[
(fg)'=f'g+fg'
\]

口诀：**前导后不导，加上前不导后导**。

## 3. 商法则

\[
\left(\frac fg\right)'
=
\frac{f'g-fg'}{g^2}
\]

口诀：**上导下不导，减去上不导下导，除以下平方**。

## 4. 链式法则

\[
[f(g(x))]'=f'(g(x))g'(x)
\]

例如：

\[
(\sin x^2)'=2x\cos x^2
\]

\[
\left[\ln(1+x^2)\right]'=\frac{2x}{1+x^2}
\]

---

# 三、常用不定积分表

## 1. 基本积分

| 被积函数 | 原函数 |
|---|---|
| \(x^n\) | \(\dfrac{x^{n+1}}{n+1}+C,\quad n\ne-1\) |
| \(\dfrac1x\) | \(\ln|x|+C\) |
| \(e^x\) | \(e^x+C\) |
| \(a^x\) | \(\dfrac{a^x}{\ln a}+C\) |
| \(\sin x\) | \(-\cos x+C\) |
| \(\cos x\) | \(\sin x+C\) |
| \(\sec^2x\) | \(\tan x+C\) |
| \(\csc^2x\) | \(-\cot x+C\) |
| \(\sec x\tan x\) | \(\sec x+C\) |
| \(\csc x\cot x\) | \(-\csc x+C\) |

特别注意：

\[
\int\frac{dx}{x}=\ln|x|+C
\]

---

## 2. 含复合函数的积分

若 \(u=u(x)\)，则：

\[
\int u^n u'\,dx
=
\frac{u^{n+1}}{n+1}+C
\quad(n\ne-1)
\]

\[
\int\frac{u'}u\,dx=\ln|u|+C
\]

\[
\int e^u u'\,dx=e^u+C
\]

\[
\int a^u u'\,dx=\frac{a^u}{\ln a}+C
\]

\[
\int \cos u\cdot u'\,dx=\sin u+C
\]

\[
\int \sin u\cdot u'\,dx=-\cos u+C
\]

\[
\int\frac{u'}{1+u^2}\,dx=\arctan u+C
\]

\[
\int\frac{u'}{\sqrt{1-u^2}}\,dx=\arcsin u+C
\]

---

## 3. 三角函数积分

\[
\int\tan x\,dx
=
-\ln|\cos x|+C
\]

也可以写成：

\[
\int\tan x\,dx=\ln|\sec x|+C
\]

\[
\int\cot x\,dx=\ln|\sin x|+C
\]

\[
\int\sec x\,dx
=
\ln|\sec x+\tan x|+C
\]

\[
\int\csc x\,dx
=
\ln|\csc x-\cot x|+C
\]

---

## 4. 常见特殊形式

设 \(a>0\)：

\[
\int\frac{dx}{a^2+x^2}
=
\frac1a\arctan\frac xa+C
\]

\[
\int\frac{dx}{\sqrt{a^2-x^2}}
=
\arcsin\frac xa+C
\]

\[
\int\frac{dx}{a^2-x^2}
=
\frac1{2a}
\ln\left|\frac{a+x}{a-x}\right|+C
\]

\[
\int\frac{dx}{x^2-a^2}
=
\frac1{2a}
\ln\left|\frac{x-a}{x+a}\right|+C
\]

\[
\int\frac{dx}{\sqrt{x^2+a^2}}
=
\ln\left|x+\sqrt{x^2+a^2}\right|+C
\]

\[
\int\frac{dx}{\sqrt{x^2-a^2}}
=
\ln\left|x+\sqrt{x^2-a^2}\right|+C
\]

---

# 四、积分方法

## 1. 线性性质

\[
\int [af(x)+bg(x)]\,dx
=
a\int f(x)\,dx+b\int g(x)\,dx
\]

## 2. 换元积分法

令：

\[
u=g(x),\qquad du=g'(x)\,dx
\]

则：

\[
\int f(g(x))g'(x)\,dx
=
\int f(u)\,du
\]

例如：

\[
\int 2x\cos(x^2)\,dx
\]

令 \(u=x^2\)，则 \(du=2x\,dx\)，所以：

\[
\int 2x\cos(x^2)\,dx
=
\sin(x^2)+C
\]

## 3. 分部积分法

\[
\boxed{\int u\,dv=uv-\int v\,du}
\]

常见选择顺序：

\[
\text{反三角函数}
>
\text{对数函数}
>
\text{幂函数}
>
\text{三角函数}
>
\text{指数函数}
\]

例如：

\[
\int xe^x\,dx=xe^x-e^x+C
\]

\[
\int x\sin x\,dx=-x\cos x+\sin x+C
\]

---

# 五、定积分和微积分基本定理

## 1. 定积分性质

\[
\int_a^b f(x)\,dx
=
-\int_b^a f(x)\,dx
\]

\[
\int_a^a f(x)\,dx=0
\]

\[
\int_a^b f(x)\,dx
=
\int_a^c f(x)\,dx+\int_c^b f(x)\,dx
\]

## 2. 牛顿—莱布尼茨公式

若 \(F'(x)=f(x)\)，则：

\[
\boxed{\int_a^b f(x)\,dx=F(b)-F(a)}
\]

也记作：

\[
\int_a^b f(x)\,dx=[F(x)]_a^b
\]

## 3. 变上限积分求导

\[
\frac d{dx}\int_a^x f(t)\,dt=f(x)
\]

更一般地：

\[
\frac d{dx}\int_{\alpha(x)}^{\beta(x)}f(t)\,dt
=
f(\beta(x))\beta'(x)
-
f(\alpha(x))\alpha'(x)
\]

---

# 六、定积分常用技巧

## 1. 奇偶函数

若 \(f(x)\) 是偶函数：

\[
\int_{-a}^a f(x)\,dx
=
2\int_0^a f(x)\,dx
\]

若 \(f(x)\) 是奇函数：

\[
\int_{-a}^a f(x)\,dx=0
\]

## 2. 定积分分部积分

\[
\int_a^b u\,dv
=
[uv]_a^b-\int_a^b v\,du
\]

## 3. 定积分换元

若 \(x=\varphi(t)\)，则：

\[
\int_a^b f(x)\,dx
=
\int_{\alpha}^{\beta}
f(\varphi(t))\varphi'(t)\,dt
\]

其中：

\[
\varphi(\alpha)=a,\qquad
\varphi(\beta)=b
\]

---

# 七、常用极限公式

\[
\lim_{x\to0}\frac{\sin x}{x}=1
\]

\[
\lim_{x\to0}\frac{\tan x}{x}=1
\]

\[
\lim_{x\to0}\frac{1-\cos x}{x^2}=\frac12
\]

\[
\lim_{x\to0}\frac{\ln(1+x)}x=1
\]

\[
\lim_{x\to0}\frac{e^x-1}{x}=1
\]

\[
\lim_{x\to0}\frac{a^x-1}{x}=\ln a
\]

\[
\lim_{x\to0}\frac{(1+x)^\alpha-1}{x}=\alpha
\]

常用等价无穷小：

\[
\sin x\sim x
\]

\[
\tan x\sim x
\]

\[
\arcsin x\sim x
\]

\[
\arctan x\sim x
\]

\[
\ln(1+x)\sim x
\]

\[
e^x-1\sim x
\]

\[
1-\cos x\sim\frac{x^2}{2}
\]

---

# 八、常见泰勒展开

\[
e^x
=
1+x+\frac{x^2}{2!}+\frac{x^3}{3!}+\cdots
\]

\[
\sin x
=
x-\frac{x^3}{3!}+\frac{x^5}{5!}-\cdots
\]

\[
\cos x
=
1-\frac{x^2}{2!}+\frac{x^4}{4!}-\cdots
\]

\[
\ln(1+x)
=
x-\frac{x^2}{2}+\frac{x^3}{3}-\frac{x^4}{4}+\cdots
\]

\[
\frac1{1-x}=1+x+x^2+x^3+\cdots
\quad(|x|<1)
\]

\[
(1+x)^\alpha
=
1+\alpha x+
\frac{\alpha(\alpha-1)}{2!}x^2+\cdots
\]

---

# 九、时间有限时优先背这 16 条

1. \((x^n)'=nx^{n-1}\)
2. \((e^x)'=e^x\)
3. \((\ln|x|)'=1/x\)
4. \((\sin x)'=\cos x\)
5. \((\cos x)'=-\sin x\)
6. \((\tan x)'=\sec^2x\)
7. 乘法法则
8. 商法则
9. 链式法则
10. \(\displaystyle\int x^n dx=\frac{x^{n+1}}{n+1}+C\)
11. \(\displaystyle\int\frac{dx}{x}=\ln|x|+C\)
12. \(\displaystyle\int e^x dx=e^x+C\)
13. \(\displaystyle\int\sin xdx=-\cos x+C\)
14. \(\displaystyle\int\cos xdx=\sin x+C\)
15. 换元积分法
16. \(\displaystyle\int_a^b f(x)dx=F(b)-F(a)\)

记忆核心是：**导数表要和链式法则一起背，积分表要和换元法一起背**。## 高数速记版：最常用导数与积分公式

### 一、导数表

\[
(C)'=0,\qquad (x^n)'=nx^{n-1}
\]

\[
(e^x)'=e^x,\qquad (a^x)'=a^x\ln a
\]

\[
(\ln|x|)'=\frac1x
\]

\[
(\sin x)'=\cos x,\qquad
(\cos x)'=-\sin x
\]

\[
(\tan x)'=\sec^2x,\qquad
(\cot x)'=-\csc^2x
\]

\[
(\sec x)'=\sec x\tan x
\]

\[
(\csc x)'=-\csc x\cot x
\]

\[
(\arcsin x)'=\frac1{\sqrt{1-x^2}}
\]

\[
(\arccos x)'=-\frac1{\sqrt{1-x^2}}
