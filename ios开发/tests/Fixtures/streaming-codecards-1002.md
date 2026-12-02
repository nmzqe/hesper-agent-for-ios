# Markdown 渲染能力压测文档（扩展版）

> 本文件用于测试富文本排版、嵌套结构、表格、代码高亮、数学公式、引用层级、列表缩进、特殊字符与 HTML 混合渲染。内容为占位示例，无实际业务含义。
>
> 如果本文档中的全部元素都能按预期渲染，说明渲染器对常见扩展语法的支持较完整。

---

## 目录

- [1. 标题层级 H1–H6](#1-标题层级-h1h6)
- [2. 文本样式与行内元素](#2-文本样式与行内元素)
- [3. 引用块与嵌套引用](#3-引用块与嵌套引用)
- [4. 列表系统](#4-列表系统)
- [5. 表格压测](#5-表格压测)
- [6. 代码块与语法高亮](#6-代码块与语法高亮)
- [7. 数学公式](#7-数学公式)
- [8. 链接、图片与分隔线](#8-链接图片与分隔线)
- [9. HTML 混合内容](#9-html-混合内容)
- [10. 特殊字符与 Unicode](#10-特殊字符与-unicode)
- [11. 嵌套组合压测](#11-嵌套组合压测)
- [12. 长段落与排版细节](#12-长段落与排版细节)
- [13. 任务列表与进度状态](#13-任务列表与进度状态)
- [14. 多语言代码测试](#14-多语言代码测试)
- [15. 公式与矩阵](#15-公式与矩阵)
- [16. 脚注与注释](#16-脚注与注释)
- [17. 复杂布局模拟](#17-复杂布局模拟)
- [18. 异常输入与边界测试](#18-异常输入与边界测试)
- [19. 超长单行与横向滚动](#19-超长单行与横向滚动)
- [20. 渲染器表现对照说明](#20-渲染器表现对照说明)

---

## 1. 标题层级 H1–H6

# 一级标题

## 二级标题

### 三级标题

#### 四级标题

##### 五级标题

###### 六级标题

####### 七级标题（超过 6 级，按普通文本处理）

---

## 2. 文本样式与行内元素

普通文本段落。这是**粗体**，这是*斜体*，这是***粗斜体***，这是~~删除线~~，这是`行内代码`。部分渲染器支持 <u>下划线</u>、<kbd>键盘键</kbd>、<mark>高亮标记</mark>、<sup>上标</sup>、<sub>下标</sub>、<abbr title="HyperText Markup Language">HTML</abbr> 缩写。

上下标测试：H~2~O、CO~2~、x^2^+y^3^、E=mc^2^。

行内代码混合：在 `const config = { debug: true, level: 3 }` 中，`debug` 应为布尔值。

多级强调嵌套：**外层粗体 *内层斜体* 仍然是粗体**，~~删除线里 `有代码` 是否被删？~~。

转义语法：\*这不是斜体\*，\_这不是下划线\_，\`这不是代码\`，\# 不是标题，\+ 不是列表。

行内 HTML：<span style="color:red">红色文字</span>，<span style="background:yellow">黄底文字</span>，<big>大号文字</big>，<small>小号文字</small>。

---

## 3. 引用块与嵌套引用

> 第一层引用，内容可以很长。引用主要用于突出显示某段内容。当引用内包含段落时，相邻行会被合并。这是第一层引用的正文部分。

> 第一层引用第二段。
>
> > 第二层嵌套引用。
> >
> > > 第三层嵌套引用。
> > >
> > > > 第四层嵌套引用。
> > > >
> > > > > 第五层嵌套引用。
> > > > >
> > > > > > 第六层嵌套引用。大多数渲染器最多支持到这里。
> > > > >
> > > > > 回到第五层。
> > > >
> > > > 回到第四层。
> > >
> > > 回到第三层。
> >
> > 回到第二层。
>
> 回到第一层。

> 引用中可以包含其他元素：
>
> - 无序列表项
> - 另一个列表项
>   1. 有序子项
>   2. 有序子项
> - [ ] 任务列表项
>
> | 表头 A | 表头 B |
> |--------|--------|
> | 值 A | 值 B |
>
> ```python
> # 引用中的代码块
> print("inside blockquote")
> ```

---

## 4. 列表系统

### 4.1 无序列表

- 一级无序项 A
- 一级无序项 B
  - 二级无序项 B1
  - 二级无序项 B2
    - 三级无序项 B2a
    - 三级无序项 B2b
      - 四级无序项
        - 五级无序项
- 一级无序项 C

- 带空行的列表项

  列表项下的独立段落，应与列表项保持缩进一致。

  ```text
  列表项下的代码块
  ```

- 松散列表项之一

  > 列表项内的引用块。

- 松散列表项之二

### 4.2 有序列表

1. 第一项
2. 第二项
   1. 子项 2.1
   2. 子项 2.2
      1. 子项 2.2.1
      2. 子项 2.2.2
3. 第三项
4. 第四项
   1. 子项 4.1
      - 混合无序子项
      - 混合无序子项
5. 第五项

### 4.3 任务列表

- [x] 已完成任务：搭建项目结构
- [x] 已完成任务：初始化依赖
- [ ] 未完成任务：编写单元测试
- [ ] 未完成任务：部署生产环境
- [ ] 待评审
- [x] 已合并
  - [ ] 子任务：修复回归问题
  - [x] 子任务：更新文档

### 4.4 定义列表（部分渲染器支持）

术语一
: 这是术语一的定义，渲染为缩进的说明文字。

术语二
: 这是术语二的定义，可以很长。
: 定义第二段。

Markdown
: 一种轻量级标记语言。

HTML
: 超文本标记语言。

---

## 5. 表格压测

### 5.1 基础表格

| 姓名 | 年龄 | 城市 | 职业 |
|------|------|------|------|
| 张三 | 28 | 北京 | 工程师 |
| 李四 | 34 | 上海 | 设计师 |
| 王五 | 41 | 广州 | 产品经理 |
| 赵六 | 22 | 深圳 | 学生 |

### 5.2 对齐方式

| 左对齐 | 居中对齐 | 右对齐 |
|:-------|:--------:|-------:|
| 内容 A | 内容 A | 内容 A |
| 这是较长的左对齐内容 | 居中内容 | 右对齐内容较长 |

### 5.3 混合内容

| 类型 | 示例 | 说明 |
|------|------|------|
| 粗体 | **粗体文字** | 应显示为粗体 |
| 斜体 | *斜体文字* | 应显示为斜体 |
| 代码 | `print("hi")` | 行内代码 |
| 链接 | [OpenAI](https://openai.com) | 应可点击 |
| 图片 | ![alt](https://via.placeholder.com/40x20) | 应显示或占位 |
| 复选框 | [x] 已完成 | 表格内任务 |

### 5.4 空单元格与转义管道

| 字段 | 值 | 备注 |
|------|----|------|
| 空值 | | 这是空单元格 |
| 管道 | `a\|b` | 转义管道 |
| 竖线 | a \| b | 直接竖线可能破坏表格 |

### 5.5 多表格连续

| 编号 | 值 |
|------|----|
| 001 | Alpha |
| 002 | Beta |
| 003 | Gamma |

| 编号 | 值 |
|------|----|
| 004 | Delta |
| 005 | Epsilon |
| 006 | Zeta |

---

## 6. 代码块与语法高亮

### 6.1 Python

```python
import asyncio
from typing import Any, Dict, List
from dataclasses import dataclass, field
from enum import Enum
import json
import re
from pathlib import Path
from collections import defaultdict, deque, Counter
from functools import lru_cache
from itertools import chain, combinations, product
import logging
import sys
import time
from datetime import datetime, timedelta
from decimal import Decimal
from fractions import Fraction
from statistics import mean, median, stdev
from concurrent.futures import ThreadPoolExecutor, ProcessPoolExecutor
from multiprocessing import Pool, Queue, Manager
import threading
import queue
import socket
import http.server
import urllib.request
import sqlite3
import hashlib
import base64
import zlib
import gzip
import bz2
import lzma
import struct
import array
import bisect
import heapq
import math
import cmath
import random
import secrets
import string
import textwrap
import unicodedata
import locale
import gettext
import codecs
import io
import os
import shutil
import tempfile
import filecmp
import csv
import xml.etree.ElementTree as ET
import html
import configparser
import argparse
import traceback
import inspect
import pkgutil
import importlib
import subprocess
import platform
import signal
import atexit
import weakref
import copy
import types
import typing
import abc
import contextlib
import contextvars
import dataclasses
import enum
import functools
import itertools
import operator
import pickle
import pprint
import sysconfig
import warnings
import zipfile
import tarfile
import pathlib
import glob
import shlex
import textwrap
import unittest
import doctest
import pdb
import webbrowser
import json
import uuid
import socket
import select
import asyncio

logger = logging.getLogger(__name__)
logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(name)s: %(message)s")

class Status(str, Enum):
    PENDING = "pending"
    RUNNING = "running"
    SUCCESS = "success"
    FAILURE = "failure"
    CANCELED = "canceled"

@dataclass
class Job:
    id: str
    status: Status = Status.PENDING
    retries: int = 0
    attributes: Dict[str, Any] = field(default_factory=dict)
    created_at: datetime = field(default_factory=datetime.now)

    def __post_init__(self) -> None:
        if not self.id:
            raise ValueError("id must not be empty")

    def retry(self) -> bool:
        if self.retries >= 3:
            self.status = Status.FAILURE
            return False
        self.retries += 1
        self.status = Status.RUNNING
        return True

    def finish(self, ok: bool = True) -> None:
        self.status = Status.SUCCESS if ok else Status.FAILURE

async def process_job(job: Job) -> None:
    logger.info("processing job %s", job.id)
    await asyncio.sleep(0.1)
    job.finish(ok=random.random() > 0.3)

async def main() -> None:
    jobs = [Job(id=f"job-{i:04d}") for i in range(100)]
    sem = asyncio.Semaphore(10)

    async def run(job: Job) -> None:
        async with sem:
            await process_job(job)

    await asyncio.gather(*(run(j) for j in jobs))
    ok_count = sum(1 for j in jobs if j.status == Status.SUCCESS)
    logger.info("done: %d/%d succeeded", ok_count, len(jobs))

if __name__ == "__main__":
    asyncio.run(main())
```

### 6.2 JavaScript / TypeScript

```typescript
import { EventEmitter } from 'events';
import fs from 'node:fs/promises';
import path from 'node:path';

interface User {
  id: string;
  name: string;
  email: string;
  age?: number;
  role: Role;
  tags: string[];
  settings: Settings;
}

interface Settings {
  theme: 'light' | 'dark' | 'system';
  language: string;
  notifications: boolean;
}

enum Role {
  Admin = 'admin',
  User = 'user',
  Guest = 'guest',
}

type Result<T> = { ok: true; data: T } | { ok: false; error: Error };

const delay = (ms: number) => new Promise(resolve => setTimeout(resolve, ms));

class UserService extends EventEmitter {
  private users = new Map<string, User>();

  static createDefaultSettings(): Settings {
    return { theme: 'system', language: 'zh-CN', notifications: true };
  }

  async add(user: User): Promise<Result<User>> {
    if (this.users.has(user.id)) {
      return { ok: false, error: new Error('duplicate id') };
    }
    this.users.set(user.id, user);
    this.emit('added', user);
    return { ok: true, data: user };
  }

  async findById(id: string): Promise<Result<User>> {
    const user = this.users.get(id);
    await delay(10);
    return user
      ? { ok: true, data: user }
      : { ok: false, error: new Error(`user ${id} not found`) };
  }

  list(filter?: (u: User) => boolean): User[] {
    const all = [...this.users.values()];
    return filter ? all.filter(filter) : all;
  }
}

(async () => {
  const service = new UserService();
  service.on('added', u => console.log('added', u.name));

  const result = await service.add({
    id: 'u-001',
    name: 'Alice',
    email: 'alice@example.com',
    role: Role.Admin,
    tags: ['vip', 'beta'],
    settings: UserService.createDefaultSettings(),
  });

  if (result.ok) {
    console.log(await service.findById(result.data.id));
  }
})();

const values = [1, 2, 3, 4, 5];
const squared = values.map(n => n ** 2).filter(n => n > 5);
const sum = values.reduce((acc, n) => acc + n, 0);
console.log({ squared, sum });

for (const [i, v] of values.entries()) {
  console.log(`${i}: ${v}`);
}

for await (const chunk of process.stdin) {
  console.log('chunk', chunk.toString());
}
```

### 6.3 Go

```go
package main

import (
    "context"
    "encoding/json"
    "errors"
    "fmt"
    "log"
    "net/http"
    "os"
    "os/signal"
    "sync"
    "syscall"
    "time"
)

type ServerConfig struct {
    Host         string        `json:"host"`
    Port         int           `json:"port"`
    ReadTimeout  time.Duration `json:"read_timeout"`
    WriteTimeout time.Duration `json:"write_timeout"`
    MaxBodyBytes int64         `json:"max_body_bytes"`
}

type App struct {
    cfg    ServerConfig
    mu     sync.RWMutex
    items  map[string]int64
    server *http.Server
}

func NewApp(cfg ServerConfig) *App {
    return &App{
        cfg:   cfg,
        items: make(map[string]int64),
    }
}

func (a *App) handleHealth(w http.ResponseWriter, r *http.Request) {
    w.Header().Set("Content-Type", "application/json")
    _ = json.NewEncoder(w).Encode(map[string]string{"status": "ok", "time": time.Now().UTC().Format(time.RFC3339)})
}

func (a *App) handleItems(w http.ResponseWriter, r *http.Request) {
    key := r.URL.Path[len("/items/"):]
    if key == "" {
        http.Error(w, "missing key", http.StatusBadRequest)
        return
    }

    switch r.Method {
    case http.MethodPut:
        var body struct {
            Value int64 `json:"value"`
        }
        if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
            http.Error(w, err.Error(), http.StatusBadRequest)
            return
        }
        a.mu.Lock()
        a.items[key] = body.Value
        a.mu.Unlock()
        w.WriteHeader(http.StatusNoContent)
    case http.MethodGet:
        a.mu.RLock()
        value, ok := a.items[key]
        a.mu.RUnlock()
        if !ok {
            http.Error(w, "not found", http.StatusNotFound)
            return
        }
        _ = json.NewEncoder(w).Encode(map[string]int64{"key": int64(len(key)), "value": value})
    case http.MethodDelete:
        a.mu.Lock()
        delete(a.items, key)
        a.mu.Unlock()
        w.WriteHeader(http.StatusNoContent)
    default:
        http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
    }
}

func (a *App) Run(ctx context.Context) error {
    mux := http.NewServeMux()
    mux.HandleFunc("/health", a.handleHealth)
    mux.HandleFunc("/items/", a.handleItems)

    a.server = &http.Server{
        Addr:         fmt.Sprintf("%s:%d", a.cfg.Host, a.cfg.Port),
        Handler:      mux,
        ReadTimeout:  a.cfg.ReadTimeout,
        WriteTimeout: a.cfg.WriteTimeout,
    }

    errCh := make(chan error, 1)
    go func() {
        log.Printf("listening on %s", a.server.Addr)
        errCh <- a.server.ListenAndServe()
    }()

    select {
    case <-ctx.Done():
        shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
        defer cancel()
        return a.server.Shutdown(shutdownCtx)
    case err := <-errCh:
        if errors.Is(err, http.ErrServerClosed) {
            return nil
        }
        return err
    }
}

func main() {
    cfg := ServerConfig{
        Host:         "127.0.0.1",
        Port:         8080,
        ReadTimeout:  5 * time.Second,
        WriteTimeout: 10 * time.Second,
        MaxBodyBytes: 1 << 20,
    }

    ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
    defer stop()

    app := NewApp(cfg)
    if err := app.Run(ctx); err != nil {
        log.Fatal(err)
    }
    _ = os.Stdout
}
```

### 6.4 Rust

```rust
use std::collections::{HashMap, HashSet};
use std::fmt;
use std::sync::Arc;
use std::{fs, io};
use std::path::{Path, PathBuf};
use std::thread;
use std::time::{Duration, Instant};

use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use thiserror::Error;
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{mpsc, oneshot, Mutex, RwLock};
use tokio::time::sleep;
use tracing::{debug, error, info, instrument, trace, warn};
use regex::Regex;
use rand::{distributions::Standard, prelude::*};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Status {
    Pending,
    Running,
    Succeeded,
    Failed,
    Canceled,
}

impl fmt::Display for Status {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:?}", self)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Task {
    pub id: u64,
    pub name: String,
    pub status: Status,
    pub labels: Vec<String>,
    pub metadata: HashMap<String, String>,
    pub created_at: chrono::DateTime<chrono::Utc>,
    pub updated_at: chrono::DateTime<chrono::Utc>,
}

#[derive(Debug, Error)]
pub enum TaskError {
    #[error("task {0} not found")]
    NotFound(u64),
    #[error("invalid status transition from {from:?} to {to:?}")]
    InvalidTransition { from: Status, to: Status },
    #[error("io error: {0}")]
    Io(#[from] io::Error),
    #[error("unknown error")]
    Unknown,
}

pub struct TaskStore {
    tasks: RwLock<HashMap<u64, Task>>,
    next_id: Mutex<u64>,
}

impl TaskStore {
    pub fn new() -> Self {
        Self {
            tasks: RwLock::new(HashMap::new()),
            next_id: Mutex::new(1),
        }
    }

    pub async fn create(&self, name: String) -> Task {
        let mut next_id = self.next_id.lock().await;
        let id = *next_id;
        *next_id += 1;
        let now = chrono::Utc::now();
        let task = Task {
            id,
            name,
            status: Status::Pending,
            labels: vec![],
            metadata: HashMap::new(),
            created_at: now,
            updated_at: now,
        };
        self.tasks.write().await.insert(id, task.clone());
        debug!("task created id={id}");
        task
    }

    pub async fn get(&self, id: u64) -> Result<Task, TaskError> {
        let tasks = self.tasks.read().await;
        let task = tasks.get(&id).cloned().ok_or(TaskError::NotFound(id))?;
        Ok(task)
    }

    pub async fn list(&self) -> Vec<Task> {
        self.tasks.read().await.values().cloned().collect()
    }

    pub async fn update_status(&self, id: u64, to: Status) -> Result<Task, TaskError> {
        let mut tasks = self.tasks.write().await;
        let task = tasks.get_mut(&id).ok_or(TaskError::NotFound(id))?;
        let from = task.status;
        let valid = matches!(
            (from, to),
            (Status::Pending, Status::Running)
                | (Status::Running, Status::Succeeded)
                | (Status::Running, Status::Failed)
                | (Status::Pending | Status::Running, Status::Canceled)
        );
        if !valid {
            return Err(TaskError::InvalidTransition { from, to });
        }
        task.status = to;
        task.updated_at = chrono::Utc::now();
        Ok(task.clone())
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt::init();
    let store = Arc::new(TaskStore::new());
    let listener = TcpListener::bind("127.0.0.1:3000").await?;
    info!("listening on {}", listener.local_addr()?);

    loop {
        let (socket, addr) = listener.accept().await?;
        let store = store.clone();
        tokio::spawn(async move {
            if let Err(e) = handle_connection(socket, store).await {
                error!("connection {addr} failed: {e:#}");
            }
        });
    }
}

async fn handle_connection(_socket: TcpStream, _store: Arc<TaskStore>) -> Result<()> {
    Ok(())
}
```

### 6.5 Java

```java
package com.example.demo;

import java.time.Duration;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Predicate;
import java.util.stream.Collectors;
import java.util.stream.Stream;

import lombok.Builder;
import lombok.Data;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;

@Data
@Builder
@RequiredArgsConstructor
@Slf4j
public class OrderService {

    private final OrderRepository repository;
    private final PricingService pricingService;
    private final ExecutorService executor = Executors.newFixedThreadPool(10);
    private final ScheduledExecutorService scheduler = Executors.newScheduledThreadPool(2);

    public CompletableFuture<List<Order>> findEligibleOrders(Customer customer, Instant from, Instant to) {
        return CompletableFuture
                .supplyAsync(() -> repository.findByCustomerAndDateBetween(customer.getId(), from, to), executor)
                .thenApply(orders -> orders.stream()
                        .filter(Order::isActive)
                        .filter(order -> order.total().compareTo(BigDecimal.ZERO) > 0)
                        .sorted(Comparator.comparing(Order::getCreatedAt).reversed())
                        .limit(500)
                        .collect(Collectors.toList()))
                .whenComplete((orders, err) -> {
                    if (err != null) {
                        log.error("failed to find orders", err);
                    } else {
                        log.info("found {} orders", orders.size());
                    }
                });
    }

    public List<Invoice> generateInvoices(List<Order> orders) {
        return orders.parallelStream()
                .map(pricingService::price)
                .filter(price -> price.getAmount().signum() > 0)
                .map(Invoice::from)
                .collect(Collectors.toList());
    }

    public void scheduleCleanup(Duration interval) {
        scheduler.scheduleAtFixedRate(() -> {
            try {
                repository.deleteExpired(LocalDateTime.now().toInstant(ZoneOffset.UTC));
            } catch (Exception e) {
                log.error("cleanup failed", e);
            }
        }, interval.toMillis(), interval.toMillis(), TimeUnit.MILLISECONDS);
    }

    public void shutdown() {
        executor.shutdown();
        scheduler.shutdown();
        try {
            if (!executor.awaitTermination(5, TimeUnit.SECONDS)) {
                executor.shutdownNow();
            }
            if (!scheduler.awaitTermination(5, TimeUnit.SECONDS)) {
                scheduler.shutdownNow();
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            log.warn("interrupted while shutting down", e);
        }
    }

    public static void main(String[] args) {
        OrderService service = OrderService.builder()
                .repository(new InMemoryOrderRepository())
                .pricingService(new DefaultPricingService())
                .build();

        try {
            List<Invoice> invoices = service.generateInvoices(List.of());
            System.out.println("invoices = " + invoices.size());
        } finally {
            service.shutdown();
        }
    }
}
```

### 6.6 C++

```cpp
#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <filesystem>
#include <fstream>
#include <functional>
#include <future>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <queue>
#include <random>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <unordered_map>
#include <variant>
#include <vector>

#include <boost/algorithm/string.hpp>
#include <boost/asio.hpp>
#include <boost/format.hpp>
#include <boost/program_options.hpp>
#include <boost/uuid/uuid.hpp>
#include <boost/uuid/uuid_generators.hpp>
#include <boost/uuid/uuid_io.hpp>

namespace demo {

using namespace std::chrono_literals;
namespace asio = boost::asio;
using boost::asio::ip::tcp;

class Connection : public std::enable_shared_from_this<Connection> {
public:
    explicit Connection(asio::io_context& io)
        : socket_(io), timer_(io) {}

    tcp::socket& socket() { return socket_; }

    void start() {
        auto self = shared_from_this();
        socket_.async_read_some(
            asio::buffer(buffer_),
            [self, this](boost::system::error_code ec, std::size_t length) {
                if (!ec) {
                    handle_request(length);
                }
            });
    }

private:
    void handle_request(std::size_t length) {
        auto self = shared_from_this();
        std::string response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK";
        asio::async_write(
            socket_,
            asio::buffer(response),
            [self, this](boost::system::error_code ec, std::size_t) {
                if (!ec) {
                    boost::system::error_code ignored;
                    socket_.shutdown(tcp::socket::shutdown_both, ignored);
                }
            });
    }

    tcp::socket socket_;
    asio::steady_timer timer_;
    std::array<char, 8192> buffer_{};
};

class Server {
public:
    Server(asio::io_context& io, uint16_t port)
        : acceptor_(io, tcp::endpoint(tcp::v4(), port)) {
        do_accept();
    }

private:
    void do_accept() {
        acceptor_.async_accept(
            [this](boost::system::error_code ec, tcp::socket socket) {
                if (!ec) {
                    std::make_shared<Connection>(std::move(socket))->start();
                }
                do_accept();
            });
    }

    tcp::acceptor acceptor_;
};

template <typename T>
concept Numeric = std::is_arithmetic_v<T>;

template <Numeric T>
auto square(T value) -> T {
    return value * value;
}

} // namespace demo

int main(int argc, char* argv[]) {
    try {
        asio::io_context io;
        demo::Server server(io, 8080);
        std::cout << "listening on 8080" << std::endl;
        io.run();
        return EXIT_SUCCESS;
    } catch (const std::exception& e) {
        std::cerr << "error: " << e.what() << std::endl;
        return EXIT_FAILURE;
    }
}
```

### 6.7 Shell

```bash
#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly LOG_FILE="${SCRIPT_DIR}/logs/run-$(date +%Y%m%d-%H%M%S).log"
readonly MAX_RETRIES=5
readonly TIMEOUT_SECONDS=30

export DEBUG="${DEBUG:-0}"
export VERBOSE="${VERBOSE:-0}"
export API_URL="${API_URL:-https://api.example.com/v1}"

log() {
  local level="$1"; shift
  local message="$*"
  printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$message" | tee -a "$LOG_FILE"
}

info() { log 'INFO' "$@"; }
warn() { log 'WARN' "$@" >&2; }
error() { log 'ERROR' "$@" >&2; }
debug() { [[ "$DEBUG" == '1' ]] && log 'DEBUG' "$@"; }

trap 'error "script interrupted"; exit 130' INT TERM
trap 'info "script done"' EXIT

check_dependencies() {
  local deps=(curl jq make gcc tar gzip python3 docker kubectl helm)
  local missing=()
  for dep in "${deps[@]}"; do
    if ! command -v "$dep" >/dev/null 2>&1; then
      missing+=("$dep")
    fi
  done
  if (( ${#missing[@]} > 0 )); then
    error "missing dependencies: ${missing[*]}"
    return 1
  fi
  info "all dependencies satisfied"
}

retry() {
  local tries=$1; shift
  local delay=${1:-2}; shift
  local attempt=1
  while (( attempt <= tries )); do
    if "$@"; then
      return 0
    fi
    if (( attempt < tries )); then
      warn "command failed (attempt ${attempt}/${tries}); retrying in ${delay}s: $*"
      sleep "$delay"
      delay=$((delay * 2))
    fi
    ((attempt++))
  done
  return 1
}

wait_for_url() {
  local url=$1
  local timeout=${2:-60}
  local start; start=$(date +%s)
  while (( $(date +%s) - start < timeout )); do
    if curl -fsS --connect-timeout 2 --max-time 5 "$url" >/dev/null; then
      return 0
    fi
    sleep 2
  done
  error "timed out waiting for ${url}"
  return 1
}

collect_env() {
  cat <<EOF
{
  "host": "$(hostname)",
  "user": "$(whoami)",
  "os": "$(uname -s)"
}
EOF
}

process_files() {
  local input_dir=$1
  local output_dir=$2
  find "$input_dir" -type f -name '*.txt' -print0 |
    while IFS= read -r -d '' file; do
      local base; base=$(basename "$file" .txt)
      awk '{print NR ":" $0}' "$file" > "$output_dir/${base}.numbered"
      debug "processed $file"
    done
}

main() {
  info "starting"
  mkdir -p "$SCRIPT_DIR/logs" "$SCRIPT_DIR/build"
  check_dependencies || exit 1

  local lock_file="$SCRIPT_DIR/.lock"
  if ! ( set -o noclobber; echo $$ > "$lock_file" ) 2>/dev/null; then
    error "another instance is running"
    exit 1
  fi
  trap 'rm -f "$lock_file" $?' EXIT

  wait_for_url "$API_URL/health" 60 || exit 1
  retry "$MAX_RETRIES" 2 make -C "$SCRIPT_DIR" build || exit 1

  info "deploying"
  ./bin/deploy --env production --force

  info "finished successfully"
}

main "$@"
```

### 6.8 SQL

```sql
-- 通用分析查询
WITH monthly_sales AS (
    SELECT
        date_trunc('month', orders.created_at) AS month,
        categories.name AS category,
        COUNT(DISTINCT orders.customer_id) AS unique_customers,
        SUM(order_items.quantity * order_items.unit_price) AS revenue,
        SUM(order_items.quantity) AS units_sold
    FROM sales.orders
    JOIN sales.order_items USING (order_id)
    JOIN product.categories ON order_items.category_id = categories.id
    WHERE orders.status IN ('completed', 'refunded')
      AND orders.created_at >= current_date - interval '12 months'
    GROUP BY 1, 2
),
category_totals AS (
    SELECT
        category,
        SUM(revenue) AS total_revenue,
        SUM(units_sold) AS total_units,
        SUM(unique_customers) AS total_customers
    FROM monthly_sales
    GROUP BY category
),
ranked_categories AS (
    SELECT
        category,
        total_revenue,
        total_units,
        total_customers,
        total_revenue / NULLIF(total_units, 0) AS avg_unit_price,
        RANK() OVER (ORDER BY total_revenue DESC) AS revenue_rank,
        DENSE_RANK() OVER (ORDER BY total_units DESC) AS units_rank,
        NTILE(4) OVER (ORDER BY total_revenue DESC) AS revenue_quartile
    FROM category_totals
)
SELECT *,
       CASE
           WHEN revenue_rank <= 10 THEN 'top-10'
           WHEN revenue_rank <= 25 THEN 'top-25'
           ELSE 'long-tail'
       END AS segment
FROM ranked_categories
WHERE total_revenue > 0
ORDER BY revenue_rank ASC
LIMIT 100;

-- 窗口函数
SELECT
    customer_id,
    order_id,
    total,
    AVG(total) OVER (PARTITION BY customer_id ORDER BY created_at ROWS BETWEEN 6 PRECEDING AND CURRENT ROW) AS moving_avg_7,
    LAG(total, 1) OVER (PARTITION BY customer_id ORDER BY created_at) AS previous_total